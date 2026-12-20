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
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/tutorial_preferences.dart';
import 'package:gymapp/services/workout_today.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/app_button.dart';
import 'package:gymapp/widgets/workout/exercise_card.dart';
import 'package:gymapp/widgets/workout/exercise_day.dart';
import 'package:gymapp/widgets/workout/set_entry_table.dart';
import 'package:gymapp/widgets/workout/workout_gestures_hint.dart';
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

  Future<void> openMenu(WidgetTester tester, String name) async {
    await tester.tap(find.byTooltip('Exercise actions for $name'));
    await tester.pumpAndSettle();
  }

  Future<void> closeMenu(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  }

  screenTest('a set marked done takes Skip and Swap off the menu', (
    tester,
  ) async {
    await activeWeek(tester);
    await open(tester);
    await openMenu(tester, 'Squat');
    expect(find.text('Skip today'), findsOneWidget);
    expect(find.text('Swap for today'), findsOneWidget);
    await closeMenu(tester);

    await tester.tap(find.byKey(const ValueKey('set-done-0')));
    await pumpWithStorage(tester);
    await tester.pumpAndSettle();
    await openMenu(tester, 'Squat');
    expect(find.text('Skip today'), findsNothing);
    expect(find.text('Swap for today'), findsNothing);
    expect(find.text('Do later'), findsOneWidget);

    await tester.tap(find.text('Replace exercise'));
    await tester.pumpAndSettle();
    expect(
      find.text('Squat has sets marked done. Untick them to replace it.'),
      findsOneWidget,
    );
    expect(find.text('Squat'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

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

  screenTest('the button under the sets marks the next waiting set done, one '
      'set at a time, and goes once none wait', (tester) async {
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

    // Each exercise names its own first waiting set. Only the one the
    // workout is up to is the filled button.
    final squat = find.byKey(const ValueKey('set-done-button-0'));
    final lunge = find.byKey(const ValueKey('set-done-button-1'));
    expect(
      find.descendant(of: squat, matching: find.text('Set 2 done')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: lunge, matching: find.text('Set 1 done')),
      findsOneWidget,
    );
    AppButtonKind kind(Finder button) =>
        tester
            .widget<AppButton>(
              find.descendant(of: button, matching: find.byType(AppButton)),
            )
            .kind;
    expect(kind(squat), AppButtonKind.primary);
    expect(kind(lunge), AppButtonKind.tonal);
    final semantics = tester.ensureSemantics();
    // A node of its own, the size of the button: merged into the card's,
    // activating it would land somewhere in the middle of the table.
    expect(
      tester.getSemantics(squat),
      matchesSemantics(
        label: 'Mark set 2 done',
        isButton: true,
        hasTapAction: true,
        size: tester.getSize(squat),
      ),
    );
    semantics.dispose();
    // It shares Add set's line.
    final addSet = find.widgetWithText(TextButton, 'Add set').first;
    expect(
      tester.getCenter(squat).dy,
      closeTo(tester.getCenter(addSet).dy, 0.1),
    );
    expect(
      tester.getRect(squat).left,
      greaterThan(tester.getRect(addSet).right),
    );

    await tester.tap(squat);
    await pumpWithStorage(tester);
    await tester.pumpAndSettle();
    expect(saved(0), [true, true]);
    // Nothing waits in Squat, so its button is gone and Add set stays;
    // the workout has moved on to Lunge.
    expect(squat, findsNothing);
    expect(find.widgetWithText(TextButton, 'Add set'), findsNWidgets(2));
    expect(kind(lunge), AppButtonKind.primary);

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

  screenTest('entering a set\'s figures marks it done with the waiting sets '
      'before it; one without reps is left quietly', (tester) async {
    SharedPreferences.setMockInitialValues({
      TutorialPreferences.setDoneGuideKey: false,
    });
    final week = await activeWeek(tester);
    await putDraft(tester, week, [
      Exercise(
        name: 'Squat',
        sets: [
          pending(80, 5),
          pending(80, 5),
          pending(80, 5),
          gym.Set(weight: 0, reps: 0, done: false),
        ],
      ),
    ]);
    await open(tester);
    List<gym.Set> saved() =>
        HiveService.getSessionById('draft')!.exercises.single.sets;
    // Marking a set done saves, so each key lets storage finish.
    Future<void> key(String label) async {
      await tester.tap(find.widgetWithText(TextButton, label).last);
      await pumpWithStorage(tester);
    }

    // Set 3 went short: its reps are entered, and the keypad closes.
    await tester.tap(find.bySemanticsLabel('Set 3 Reps'));
    await tester.pumpAndSettle();
    await key('4');
    await key('Next');
    expect(find.bySemanticsLabel('Set 4 Kg'), findsWidgets);
    expect([for (final s in saved()) s.done], [true, true, true, false]);
    expect(saved()[2].reps, 4);

    // A weight on the empty row with no reps can't be done: nothing is
    // marked and nothing is said.
    await key('2');
    await key('0');
    await tester.binding.handlePopRoute();
    await pumpWithStorage(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(saved().last.done, isFalse);
    expect(saved().last.weight, 20);
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  screenTest('a week that cannot start has no ticks', (tester) async {
    await activeWeek(tester);
    await tester.runAsync(
      () => TrainingBlockRepository(
        ownerId: () => null,
      ).createBlock(splitId: 's', name: 'Next', weekCount: 2),
    );
    await open(tester);
    expect(find.byKey(const ValueKey('set-done-0')), findsOneWidget);

    await tester.tap(find.text('Block 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await pumpWithStorage(tester);
    expect(find.text('Next · Week 1'), findsOneWidget);
    expect(find.byKey(const ValueKey('set-done-0')), findsNothing);
    expect(find.byKey(const ValueKey('set-done-button-0')), findsNothing);
    expect(find.textContaining(kSetDoneGuideTitle), findsNothing);
    expect(tester.takeException(), isNull);
  });

  screenTest('a log shows a skipped exercise and what it left', (tester) async {
    final week = await activeWeek(tester);
    await tester.runAsync(
      () => HiveService.putSessionRaw(
        WorkoutSession(
          id: 'log',
          splitId: 's',
          planId: 'p',
          planName: 'Push',
          trainingWeekId: week,
          date: now,
          isCompleted: true,
          durationSeconds: 60,
          exercises: [
            // Logged before logs dropped the skip, then given a set.
            Exercise(
              name: 'Squat',
              sets: [gym.Set(weight: 80, reps: 5)],
              unperformed: [pending(70, 5)],
              adjustments: {TodayAdjustments.skipped: true},
            ),
            Exercise(
              name: 'Lunge',
              sets: const [],
              unperformed: [pending(20, 10), pending(20, 10)],
            ),
          ],
        ),
      ),
    );
    await open(tester);
    expect(find.byKey(const ValueKey('set_entry_row_0')), findsOneWidget);
    expect(
      find.text('Not logged. 2 sets stay planned for next time.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Previous lines up with the rows a short day left out', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(const Color(0xFF008D8D), Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ExerciseCard(
              exercise: Exercise(
                name: 'Squat',
                sets: [done(80, 5), done(70, 6), pending(60, 8)],
              ),
              exerciseIndex: 0,
              accent: const Color(0xFF41B9B9),
              // Last time row 2 was left out: 80 × 5 and 60 × 8 were logged.
              previousSets: [
                gym.Set(weight: 80, reps: 5),
                gym.Set(weight: 60, reps: 8),
              ],
              day: const ExerciseDay(live: true, previousOmitted: [1]),
              onSetRpeChanged: (_, _, _) {},
              onAddSet: (_) {},
              onDeleteSet: (_, _) {},
              onAddNote: (_) {},
              onRename: (_) {},
              onDeleteExercise: (_) {},
            ),
          ),
        ),
      ),
    );
    final table = tester.widget<SetEntryTable>(find.byType(SetEntryTable));
    expect(table.sets.map((s) => s.previous), ['80 × 5', null, '60 × 8']);
    // 70 × 6 has nothing to beat; it is not compared with 60 × 8.
    expect(table.sets.map((s) => s.beatsPrevious), [false, false, false]);
  });

  screenTest('Previous after a short day follows the rows next week', (
    tester,
  ) async {
    // A block of two weeks, so logging the first moves on to the second.
    final week =
        (await tester.runAsync(() async {
          final repo = TrainingBlockRepository(ownerId: () => null);
          final block = await repo.createBlock(
            splitId: 's',
            name: 'Build',
            weekCount: 2,
          );
          await TrainingBlockMigration().normalize(ownerId: null);
          return repo.weeksForBlock('s', block.id).single.id;
        }))!;
    await putDraft(tester, week, [
      Exercise(name: 'Squat', sets: [done(80, 5), pending(70, 5), done(60, 8)]),
    ]);
    const notifications = MethodChannel(
      'com.aalishms.opengym/workout_timer_notification',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      notifications,
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        notifications,
        null,
      ),
    );
    await open(tester);
    await tester.tap(find.byTooltip('Finish workout'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('finish-performed-only')));
    final summaryDone = find.byKey(const ValueKey('summary-done'));
    for (var i = 0; i < 100 && summaryDone.evaluate().isEmpty; i++) {
      await pumpWithStorage(tester);
    }
    expect(HiveService.getSessionById('draft')!.isCompleted, isTrue);
    await tester.tap(summaryDone);
    await tester.pumpAndSettle();
    String? next;
    for (var i = 0; i < 100 && (next == null || next == week); i++) {
      await pumpWithStorage(tester);
      next = HiveService.progressForPlan('s', 'p')!.activeWeekId;
    }
    expect(next, isNot(week));
    await tester.tap(find.byKey(ValueKey('training-week-$next')));
    await pumpWithStorage(tester);
    await tester.pumpAndSettle();
    final table = tester.widget<SetEntryTable>(find.byType(SetEntryTable));
    expect(table.sets.map((s) => s.weight), [80, 70, 60]);
    expect(table.sets.map((s) => s.previous), ['80 × 5', null, '60 × 8']);
    expect(tester.takeException(), isNull);
  });
}
