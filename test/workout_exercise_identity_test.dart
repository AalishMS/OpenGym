import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/tutorial_preferences.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/app_button.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

void main() {
  final harness = HiveTestHarness();

  setUpAll(() async {
    await loadTestFonts();
    // The set-done guide is not what these measure, and it moves the log.
    SharedPreferences.setMockInitialValues({
      TutorialPreferences.setDoneGuideKey: false,
    });
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
    );
  });
  setUp(() => harness.open());

  // Close Hive while the widget test can still pump its write zone.
  void workoutTest(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        try {
          await body(tester);
        } finally {
          await closeStorageWithFrames(tester, harness.close);
        }
      });

  final push = WorkoutPlan(
    id: 'push',
    name: 'Push',
    exercises: [
      ExerciseTemplate(name: 'Bench Press', sets: 2),
      ExerciseTemplate(name: 'Cable Fly', sets: 1),
    ],
  );
  final upper = WorkoutPlan(
    id: 'upper',
    name: 'Upper',
    exercises: [
      ExerciseTemplate(name: 'bench press', sets: 3),
      ExerciseTemplate(name: 'Squat', sets: 3),
    ],
  );

  WorkoutSession log(
    String id,
    String planId,
    DateTime date,
    List<Exercise> exercises,
  ) => WorkoutSession(
    id: id,
    planId: planId,
    planName: planId == 'push' ? 'Push' : 'Upper',
    date: date,
    weekNumber: 1,
    exercises: exercises,
  );

  /// Push Week 1 is logged, so the logger opens Week 2 seeded from it.
  Future<void> open(
    WidgetTester tester, {
    List<WorkoutSession> extra = const [],
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 900);
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final sessions = Hive.box<WorkoutSession>(HiveService.sessionsBox);
      for (final plan in [push, upper]) {
        await Hive.box<WorkoutPlan>(HiveService.plansBox).put(plan.id, plan);
      }
      for (final session in [
        log('push-1', 'push', DateTime(2026, 1, 1), [
          Exercise(
            name: 'Bench Press',
            sets: [Set(weight: 80, reps: 8), Set(weight: 75, reps: 10)],
          ),
          Exercise(name: 'Cable Fly', sets: [Set(weight: 20, reps: 12)]),
        ]),
        ...extra,
      ]) {
        await sessions.put(session.id, session);
      }
      await harness.prepareTraining([push, upper]);
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
          ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
        ],
        child: MaterialApp(
          theme: buildTheme(const Color(0xFF00A8FF), Brightness.light),
          home: WorkoutScreen(
            plan: HiveService.getPlanById('push')!,
            planIndex: 0,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Opens the sheet that replaces, renames or deletes [exercise].
  Future<void> editExercise(WidgetTester tester, String exercise) async {
    await tester.tap(find.byTooltip('Exercise actions for $exercise'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit exercise'));
    await tester.pumpAndSettle();
  }

  List<String> names(Iterable<dynamic> exercises) => [
    for (final exercise in exercises) exercise.name as String,
  ];

  workoutTest('replace uses the latest logged sets for the new exercise', (
    tester,
  ) async {
    await open(
      tester,
      extra: [
        log('upper-old', 'upper', DateTime(2026, 1, 2), [
          Exercise(name: 'Squat', sets: [Set(weight: 90, reps: 3)]),
        ]),
        log('upper-new', 'upper', DateTime(2026, 1, 9), [
          Exercise(
            name: 'Squat',
            sets: [Set(weight: 100, reps: 5, rpe: 8, note: 'Belt')],
            note: 'Old cue',
          ),
        ]),
      ],
    );
    await editExercise(tester, 'Bench Press');
    await tester.tap(find.text('Replace from now on'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Search exercises'),
      'squat',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Squat').first);
    await pumpWithStorage(tester);

    expect(find.text('Replace Bench Press'), findsNothing);
    // The swap is in the workout already; the plan is only changed on request.
    expect(find.text('Also change the plan?'), findsOneWidget);
    await tester.tap(find.text('Keep plan'));
    await pumpWithStorage(tester);
    expect(find.text('Also change the plan?'), findsNothing);
    final draft =
        HiveService.getSessionForPlanAndWeek('Push', 2, 'test-split')!;
    expect(names(draft.exercises), ['Squat', 'Cable Fly']);
    final squat = draft.exercises.first;
    expect(squat.exerciseId, 'builtin:squat');
    expect(squat.note, isNull);
    // Two sets kept; both take the latest Squat performance in the split.
    expect(
      [for (final s in squat.sets) (s.weight, s.reps, s.rpe, s.note)],
      [(100.0, 5, null, null), (100.0, 5, null, null)],
    );
    // Keeping the plan leaves it, and what the draft recorded of it, alone.
    expect(names(HiveService.getPlanById('push')!.exercises), [
      'Bench Press',
      'Cable Fly',
    ]);
    expect(draft.planExerciseIds, [
      ExerciseCatalog.identity('Bench Press'),
      ExerciseCatalog.identity('Cable Fly'),
    ]);
    expect(tester.takeException(), isNull);
  });

  Future<void> replace(
    WidgetTester tester,
    String exercise, {
    required String search,
    required String pick,
  }) async {
    await editExercise(tester, exercise);
    await tester.tap(find.text('Replace from now on'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Search exercises'),
      search,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(pick).first);
    await pumpWithStorage(tester);
  }

  workoutTest('after a swap, Change plan makes the same swap in the plan', (
    tester,
  ) async {
    await open(
      tester,
      extra: [
        log('upper-new', 'upper', DateTime(2026, 1, 9), [
          Exercise(name: 'Squat', sets: [Set(weight: 100, reps: 5)]),
        ]),
      ],
    );
    await replace(tester, 'Bench Press', search: 'squat', pick: 'Squat');
    await tester.tap(find.widgetWithText(AppButton, 'Change plan'));
    await pumpWithStorage(tester);

    expect(find.text('Also change the plan?'), findsNothing);
    expect(find.text('Push plan now has Squat'), findsOneWidget);
    final plan = HiveService.getPlanById('push')!;
    expect(names(plan.exercises), ['Squat', 'Cable Fly']);
    final squat = plan.exercises.first;
    expect(squat.exerciseId, 'builtin:squat');
    // The plan's two sets, with the replacement's latest logged values.
    expect(squat.sets, 2);
    expect(
      [for (final t in squat.setTargets!) (t.reps, t.weight)],
      [(5, 100.0), (5, 100.0)],
    );
    // Only this plan changes, and the workout keeps what was swapped in.
    expect(names(HiveService.getPlanById('upper')!.exercises), [
      'bench press',
      'Squat',
    ]);
    final draft =
        HiveService.getSessionForPlanAndWeek('Push', 2, 'test-split')!;
    expect(names(draft.exercises), ['Squat', 'Cable Fly']);
    // The draft has seen the plan's swap, so next week does not read Squat
    // as an exercise the plan gained since.
    expect(draft.planExerciseIds, [
      'builtin:squat',
      ExerciseCatalog.identity('Cable Fly'),
    ]);
    expect(tester.takeException(), isNull);
  });

  workoutTest('Change plan never brings back a plan deleted meanwhile', (
    tester,
  ) async {
    await open(tester);
    await replace(tester, 'Bench Press', search: 'squat', pick: 'Squat');
    expect(find.text('Also change the plan?'), findsOneWidget);
    // A sync deletes the plan while the question is open.
    final deletedAt = DateTime(2026, 6, 1);
    await tester.runAsync(() async {
      final plan = HiveService.getPlanById('push')!..deletedAt = deletedAt;
      await HiveService.putPlanRaw(plan);
    });
    await tester.tap(find.widgetWithText(AppButton, 'Change plan'));
    await pumpWithStorage(tester);

    final plan = HiveService.getPlanById('push')!;
    expect(plan.deletedAt, deletedAt);
    expect(names(plan.exercises), ['Bench Press', 'Cable Fly']);
    expect(
      find.text('Could not change the plan. Try again or keep the plan.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
