import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/navigation/workout_destination.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/tutorial_preferences.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/theme/motion.dart';
import 'package:gymapp/utils/training_block_identity.dart';
import 'package:gymapp/widgets/workout/exercise_card.dart';
import 'package:gymapp/widgets/workout/training_block_strip.dart';
import 'package:gymapp/widgets/workout/workout_header.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

/// The plan on show: the one the plan tabs have selected.
String shownPlan(WidgetTester tester) {
  final tabs = tester.widget<WorkoutPlanTabs>(find.byType(WorkoutPlanTabs));
  return tabs.plans[tabs.selectedIndex].name;
}

void main() {
  final harness = HiveTestHarness();
  final writes = <WorkoutSession>[];
  var failWrites = false;
  void workoutTest(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        try {
          await body(tester);
        } finally {
          await closeStorageWithFrames(tester, harness.close);
        }
      });
  setUp(() async {
    writes.clear();
    failWrites = false;
    await harness.open();
  });
  final plan = WorkoutPlan(
    id: 'continuous-log',
    name: 'Push day',
    planColor: 4,
    exercises: [
      ExerciseTemplate(
        name: 'Bench Press',
        sets: 4,
        setTargets: [
          for (var i = 0; i < 4; i++) SetTemplate(reps: 8, weight: 70),
        ],
      ),
      ExerciseTemplate(name: 'Incline Dumbbell Press', sets: 3),
      ExerciseTemplate(name: 'Overhead Press', sets: 3),
    ],
  );
  final exercises = [
    Exercise(
      name: 'Bench Press',
      sets: [
        gym.Set(weight: 70, reps: 8, rpe: 8),
        gym.Set(weight: 70, reps: 8, rpe: 8),
        gym.Set(weight: 70, reps: 7, rpe: 9),
        gym.Set(weight: 70, reps: 5, rpe: 10),
      ],
    ),
    Exercise(
      name: 'Incline Dumbbell Press',
      sets: [
        gym.Set(weight: 32, reps: 10, rpe: 7),
        gym.Set(weight: 32, reps: 10, rpe: 8),
        gym.Set(weight: 32, reps: 8, rpe: 9),
      ],
    ),
    Exercise(
      name: 'Overhead Press',
      sets: [
        gym.Set(weight: 50, reps: 8, rpe: 7),
        gym.Set(weight: 50, reps: 8, rpe: 8),
        gym.Set(weight: 50, reps: 6, rpe: 9),
      ],
    ),
  ];

  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });
  tearDownAll(harness.close);

  Future<void> seed({bool completed = false, bool started = false}) async {
    final box = Hive.box<WorkoutSession>(HiveService.sessionsBox);
    await box.clear();
    for (final week in [5, 6]) {
      final session = WorkoutSession(
        id: 'week-$week',
        planId: plan.id,
        planName: plan.name,
        date: DateTime(2026, 9, week),
        weekNumber: week,
        isCompleted: week == 5 || completed,
        startedAt: week == 6 && started ? DateTime(2026, 9, 6) : null,
        durationSeconds: 0,
        exercises: exercises,
      );
      await box.put(session.id, session);
    }
    await harness.prepareTraining([plan]);
  }

  Widget host({double scale = 1}) => MultiProvider(
    key: UniqueKey(),
    providers: [
      ChangeNotifierProvider<WorkoutPlanProvider>(
        create:
            (_) => _Plans([
              plan.copyWith(id: 'full-body', name: 'Full body'),
              plan,
              plan.copyWith(id: 'upper-body', name: 'Upper body'),
              plan.copyWith(id: 'leg-day', name: 'Leg day'),
              plan.copyWith(id: 'pull-day', name: 'Pull day'),
            ]),
      ),
      ChangeNotifierProvider<WorkoutSessionProvider>(
        create: (_) => _Sessions(writes, () => failWrites),
      ),
    ],
    child: MaterialApp(
      theme: buildTheme(const Color(0xFF008D8D), Brightness.light),
      builder:
          (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
      home: WorkoutScreen(
        plan: plan,
        planIndex: 1,
        destination: WorkoutDestination.week(
          plan.id!,
          legacyTrainingWeekId(plan.splitId!, 6),
        ),
      ),
    ),
  );

  workoutTest('the log fits the narrowest phone with the largest text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 844);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      TutorialPreferences.setDoneGuideKey: false,
    });
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    // Started, so the header carries its fullest set: clock, Finish, menu.
    await tester.runAsync(() => seed(started: true));
    await tester.pumpWidget(host(scale: 2));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.text('Overhead Press'),
      300,
      scrollable: find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Overhead Press'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  workoutTest(
    'swiping the set table changes plans and restores the saved workout week',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await tester.runAsync(() => seed());
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();

      final card = find.byType(ExerciseCard).first;
      final row = find.descendant(
        of: card,
        matching: find.byKey(const ValueKey('set_entry_row_0')),
      );
      int selectedWeek() {
        final strip = tester.widget<TrainingBlockStrip>(
          find.byType(TrainingBlockStrip),
        );
        return strip.weeksByBlock.values
            .expand((w) => w)
            .firstWhere((w) => w.id == strip.selectedWeekId)
            .number;
      }

      expect(selectedWeek(), 6);
      await tester.flingFrom(tester.getCenter(row), const Offset(120, 0), 1000);
      await tester.pumpAndSettle();
      expect(shownPlan(tester), 'Full body');
      expect(selectedWeek(), 1);
      await tester.flingFrom(
        tester.getCenter(row),
        const Offset(-120, 0),
        1000,
      );
      await tester.pumpAndSettle();
      expect(shownPlan(tester), 'Push day');
      expect(selectedWeek(), 6);
      expect(tester.widget<ExerciseCard>(card).exercise.sets.first.weight, 70);
      expect(writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  List<String> savedOrder() =>
      HiveService.getSessionById(
        'week-6',
      )!.exercises.map((exercise) => exercise.name).toList();

  workoutTest('an exercise held by its name can be dragged into a new place', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() => seed());
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    final folded = find.byKey(const ValueKey('exercise-reorder'));
    expect(folded, findsNothing);

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Bench Press')),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 20));
    await tester.pump(AppMotion.standard);
    expect(folded, findsOneWidget);
    double top(String name) =>
        tester
            .getRect(find.descendant(of: folded, matching: find.text(name)))
            .top;
    final step = top('Overhead Press') - top('Incline Dumbbell Press');
    // Two rows down, in small moves as a finger makes them.
    for (var moved = 0.0; moved < step * 2 + 4; moved += 10) {
      await gesture.moveBy(const Offset(0, 10));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(AppMotion.standard);
    await gesture.up();
    await pumpWithStorage(tester);
    await tester.pumpAndSettle();
    expect(folded, findsNothing);
    expect(savedOrder(), [
      'Incline Dumbbell Press',
      'Overhead Press',
      'Bench Press',
    ]);
    expect(tester.takeException(), isNull);
  });

  workoutTest('completed log edits in place and stays logged', (tester) async {
    await tester.runAsync(() => seed(completed: true));
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Exercise actions for Bench Press'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit exercise'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move down'));
    await pumpWithStorage(tester);
    var saved = HiveService.getSessionById('week-6')!;
    expect(saved.isCompleted, isTrue);
    expect(saved.exercises.first.name, 'Incline Dumbbell Press');
    expect(saved.planName, plan.name);

    await tester.tap(find.text('Add set').first);
    await pumpWithStorage(tester);
    saved = HiveService.getSessionById('week-6')!;
    expect(saved.isCompleted, isTrue);
    expect(saved.exercises.first.sets, hasLength(4));
    expect(tester.takeException(), isNull);
  });

  workoutTest('completed log corrects its date and duration', (tester) async {
    await tester.runAsync(() => seed(completed: true));
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Workout actions'));
    await tester.pumpAndSettle();
    expect(find.text('Discard workout'), findsNothing);
    await tester.tap(find.text('Edit date and duration'));
    await tester.pumpAndSettle();
    expect(find.text('6 Sep 2026'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('workout-duration-hours')),
      '24',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('workout-time-error')), findsOneWidget);
    expect(writes, isEmpty);

    await tester.enterText(
      find.byKey(const ValueKey('workout-duration-hours')),
      '1',
    );
    await tester.enterText(
      find.byKey(const ValueKey('workout-duration-minutes')),
      '5',
    );
    await tester.tap(find.text('Save'));
    await pumpWithStorage(tester);
    final saved = HiveService.getSessionById('week-6')!;
    expect(saved.isCompleted, isTrue);
    expect(saved.durationSeconds, 65 * 60);
    expect(saved.date, DateTime(2026, 9, 6));
    expect(find.textContaining('1:05:00'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  workoutTest('changing only the date keeps a sub-minute duration', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await seed(completed: true);
      final box = Hive.box<WorkoutSession>(HiveService.sessionsBox);
      await box.put(
        'week-6',
        box
            .get('week-6')!
            .copyWith(
              startedAt: DateTime(2026, 9, 6, 18),
              date: DateTime(2026, 9, 6, 18),
              durationSeconds: 42,
            ),
      );
    });
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Workout actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit date and duration'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('workout-date')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(CalendarDatePicker),
        matching: find.text('4'),
      ),
    );
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await pumpWithStorage(tester);
    expect(find.byKey(const ValueKey('workout-time-error')), findsNothing);
    final saved = HiveService.getSessionById('week-6')!;
    expect(saved.date, DateTime(2026, 9, 4, 18));
    expect(saved.startedAt, DateTime(2026, 9, 4, 18));
    expect(saved.durationSeconds, 42);
    expect(tester.takeException(), isNull);
  });

  workoutTest('unsaved edits to a logged workout leave through saving', (
    tester,
  ) async {
    await tester.runAsync(() => seed(completed: true));
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    bool canPop() =>
        tester
            .widget<PopScope<Object?>>(
              find
                  .descendant(
                    of: find.byType(WorkoutScreen),
                    matching: find.byWidgetPredicate((w) => w is PopScope),
                  )
                  .first,
            )
            .canPop;
    expect(canPop(), isTrue);
    failWrites = true;
    await tester.tap(find.text('Add set').first);
    await pumpWithStorage(tester);
    // The failed autosave keeps the edit, so Back must retry it, not pop.
    expect(find.text('Retry'), findsOneWidget);
    expect(canPop(), isFalse);
    failWrites = false;
    await tester.tap(find.text('Retry'));
    await pumpWithStorage(tester);
    expect(canPop(), isTrue);
    expect(
      HiveService.getSessionById('week-6')!.exercises.first.sets,
      hasLength(5),
    );
    expect(tester.takeException(), isNull);
  });
}

class _Plans extends WorkoutPlanProvider {
  final List<WorkoutPlan> values;
  _Plans(this.values);

  @override
  List<WorkoutPlan> get plans => values;
}

class _Sessions extends WorkoutSessionProvider {
  final List<WorkoutSession> writes;
  final bool Function() fail;
  _Sessions(this.writes, this.fail);

  @override
  Future<void> upsertSession(WorkoutSession session) async {
    if (fail()) throw StateError('disk full');
    await super.upsertSession(session);
    writes.add(session);
  }
}
