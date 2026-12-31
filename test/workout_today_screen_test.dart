import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
    // The timer notification has no plugin in tests.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(
            'com.aalishms.opengym/workout_timer_notification',
          ),
          (_) async => null,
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

  group('a set with no weight yet', () {
    List<(double, bool?)> saved([int exercise = 0]) => [
      for (final set
          in HiveService.getSessionById('draft')!.exercises[exercise].sets)
        (set.weight, set.done),
    ];
    Finder done(int set) => find.byKey(ValueKey('set-done-$set'));

    /// Settles with the keypad open, whose caret never rests.
    Future<void> settle(WidgetTester tester) async {
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
    }

    /// The keypad is open on set [set]'s weight.
    void expectAsked(WidgetTester tester, int set) {
      expect(find.byType(BottomSheet), findsOneWidget);
      final cell = tester.widget<Semantics>(
        find.bySemanticsLabel('Set $set Kg').last,
      );
      expect(cell.properties.selected, isTrue);
    }

    Future<void> type(WidgetTester tester, String keys) async {
      for (final key in keys.split('')) {
        await tester.tap(find.widgetWithText(TextButton, key).last);
        await settle(tester);
      }
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(BottomSheet), findsNothing);
    }

    screenTest('is asked for its weight however it is marked done', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        TutorialPreferences.setDoneGuideKey: false,
      });
      final week = await activeWeek(tester);
      await putDraft(tester, week, [
        Exercise(
          name: 'Squat',
          sets: [for (var i = 0; i < 4; i++) pending(0, 5)],
        ),
      ]);
      await open(tester);

      // From its number.
      await tester.tap(done(0));
      await settle(tester);
      expectAsked(tester, 1);
      expect(saved(), everyElement((0.0, false)));
      await type(tester, '60');
      expect(saved().first, (60.0, true));

      // From the button under the table.
      await tester.tap(find.byKey(const ValueKey('set-done-button-0')));
      await settle(tester);
      expectAsked(tester, 2);
      // Reps alone don't log it.
      await tester.tap(find.widgetWithText(TextButton, 'Next'));
      await settle(tester);
      await type(tester, '6');
      expect(saved()[1], (0.0, false));
      await tester.tap(done(1));
      await settle(tester);
      await type(tester, '62');
      expect(saved()[1], (62.0, true));

      // From the exercise's menu.
      await tester.tap(find.byTooltip('Exercise actions for Squat'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mark all sets done'));
      await settle(tester);
      expectAsked(tester, 3);
      await type(tester, '64');

      // From Finish, when it would log every set.
      await tester.tap(find.byKey(const ValueKey('finish-workout')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('finish-log')));
      await settle(tester);
      expectAsked(tester, 4);
      expect(HiveService.getSessionById('draft')!.isCompleted, isFalse);
      expect(saved(), [(60.0, true), (62.0, true), (64.0, true), (0.0, false)]);
      await type(tester, '66');
      expect(saved().last, (66.0, true));
      expect(tester.takeException(), isNull);
    });

    screenTest('is asked for by Finish with nothing marked done, even off '
        'screen, and can be 0', (tester) async {
      SharedPreferences.setMockInitialValues({
        TutorialPreferences.setDoneGuideKey: false,
      });
      final week = await activeWeek(tester);
      await putDraft(tester, week, [
        for (final name in ['Squat', 'Lunge', 'Leg Press', 'Leg Curl'])
          Exercise(
            name: name,
            sets: [for (var i = 0; i < 5; i++) pending(40, 5)],
          ),
        Exercise(name: 'My own lift', sets: [pending(0, 12), pending(0, 12)]),
      ]);
      await open(tester);
      expect(find.text('My own lift'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('finish-workout')));
      await settle(tester);
      expect(find.text('Log workout?'), findsNothing);
      expect(find.text('My own lift'), findsOneWidget);
      expectAsked(tester, 1);

      await type(tester, '0');
      expect(saved(4), [(0.0, true), (0.0, false)]);
      // 0 is how this one is logged, so its next set isn't asked about.
      await tester.tap(find.byKey(const ValueKey('set-done-button-4')));
      await settle(tester);
      expect(find.byType(BottomSheet), findsNothing);
      expect(saved(4), [(0.0, true), (0.0, true)]);
      expect(tester.takeException(), isNull);
    });
  });
}
