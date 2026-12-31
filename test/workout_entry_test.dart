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
import 'package:gymapp/services/hive_service.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

void main() {
  final hiveHarness = HiveTestHarness();

  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
    );
  });
  setUp(() => hiveHarness.open());

  // Hive's write queue retains its originating zone. Close while this widget
  // test can still pump that zone, then give each test a fresh directory.
  void workoutTest(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        try {
          await body(tester);
        } finally {
          await closeStorageWithFrames(tester, hiveHarness.close);
        }
      });

  workoutTest(
    'sets typed, added and deleted are saved, and last week keeps its own',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 880);
      addTearDown(tester.view.reset);
      final plan = WorkoutPlan(
        id: 'plan-entry',
        name: 'Push',
        exercises: [ExerciseTemplate(name: 'Bench Press', sets: 2)],
      );
      await tester.runAsync(() async {
        await Hive.box<WorkoutPlan>(HiveService.plansBox).put(plan.id, plan);
        await Hive.box<WorkoutSession>(HiveService.sessionsBox).put(
          'previous',
          WorkoutSession(
            id: 'previous',
            planId: plan.id,
            planName: plan.name,
            date: DateTime(2026, 1, 1),
            weekNumber: 1,
            exercises: [
              Exercise(
                name: 'Bench Press',
                sets: [
                  Set(weight: 80, reps: 8, rpe: 7, note: 'steady'),
                  Set(weight: 75, reps: 10, rpe: 9),
                ],
              ),
            ],
          ),
        );
      });
      await tester.runAsync(() => hiveHarness.prepareTraining([plan]));
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
            ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
          ],
          child: MaterialApp(home: WorkoutScreen(plan: plan, planIndex: 0)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('80 × 8'), findsOneWidget);
      expect(find.text('75 × 10'), findsOneWidget);
      // Opening a week is only a preview; nothing is saved until an edit.
      expect(
        HiveService.getSessionForPlanAndWeek('Push', 2, plan.splitId),
        isNull,
      );
      await tester.tap(find.bySemanticsLabel('Set 1 Kg').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('RPE').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('8').last);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Set 1 Kg').last);
      await tester.pumpAndSettle();
      // The set is rated, so Next passes its RPE on the way to set 2.
      for (final key in ['5', '0', 'Next', '6', 'Next', 'Next', '4', '5']) {
        await tester.tap(find.text(key).last);
        await pumpWithStorage(tester);
      }
      await tester.tap(find.bySemanticsLabel('Close keypad'));
      await pumpWithStorage(tester);
      final saved =
          HiveService.getSessionForPlanAndWeek('Push', 2, plan.splitId)!;
      expect(saved.exercises.single.sets[0].weight, 50);
      expect(saved.exercises.single.sets[0].reps, 6);
      expect(saved.exercises.single.sets[0].rpe, 8);
      expect(saved.exercises.single.sets[0].note, isNull);
      expect(saved.exercises.single.sets[1].weight, 45);
      expect(
        HiveService.getSessionForPlanAndWeek(
          'Push',
          1,
          plan.splitId,
        )!.exercises.single.sets[0].weight,
        80,
      );
      expect(find.text('80 × 8'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Add set'));
      await pumpWithStorage(tester);
      final duplicated =
          HiveService.getSessionForPlanAndWeek('Push', 2, plan.splitId)!;
      expect(duplicated.exercises.single.sets, hasLength(3));
      expect(duplicated.exercises.single.sets.last.weight, 45);
      expect(duplicated.exercises.single.sets.last.reps, 10);
      expect(duplicated.exercises.single.sets.last.rpe, 9);
      Future<void> deleteSet(int number) async {
        await tester.ensureVisible(find.bySemanticsLabel('Set $number Kg'));
        await tester.longPress(find.bySemanticsLabel('Set $number Kg'));
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);
        await tester.tap(find.text('Delete set'));
        await pumpWithStorage(tester);
      }

      Exercise lift() =>
          HiveService.getSessionForPlanAndWeek(
            'Push',
            2,
            plan.splitId,
          )!.exercises.single;
      await deleteSet(3);
      expect(lift().sets, hasLength(2));
      await deleteSet(2);
      expect(lift().sets.single.weight, 50);
      await deleteSet(1);
      expect(find.text('No sets added yet'), findsOneWidget);
      expect(lift().sets, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  workoutTest(
    'Back saves the set being typed, closes the keypad and leaves the '
    'workout usable',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 880);
      addTearDown(tester.view.reset);
      final plan = WorkoutPlan(
        id: 'back-keypad',
        name: 'Back keypad',
        exercises: [ExerciseTemplate(name: 'Bench Press', sets: 1)],
      );
      await tester.runAsync(() => HiveService.upsertPlan(plan));
      await tester.runAsync(() => hiveHarness.prepareTraining([plan]));
      final navigator = GlobalKey<NavigatorState>();
      final sessions = _RecordingSessions();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
            ChangeNotifierProvider<WorkoutSessionProvider>.value(
              value: sessions,
            ),
          ],
          child: MaterialApp(
            navigatorKey: navigator,
            home: const Scaffold(body: Text('Home')),
          ),
        ),
      );
      navigator.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => WorkoutScreen(plan: plan, planIndex: 0),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('5').last);
      await tester.pump();

      await tester.tap(find.byTooltip('Back'));
      await pumpWithStorage(tester);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byType(WorkoutScreen), findsOneWidget);
      expect(sessions.saved!.exercises.single.sets.single.weight, 5);

      // The old toolbar path swallowed every tap after closing the keypad.
      await tester.tap(find.bySemanticsLabel('Add set'));
      await pumpWithStorage(tester);
      expect(find.bySemanticsLabel('Set 2 Kg'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await pumpWithStorage(tester);
      expect(find.text('Home'), findsOneWidget);
      expect(find.byType(WorkoutScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  workoutTest('workout add exercise opens the library picker and autosaves', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 880);
    addTearDown(tester.view.reset);
    final plan = WorkoutPlan(
      id: 'plan-library-picker',
      name: 'Library picker',
      exercises: [ExerciseTemplate(name: 'Bench Press', sets: 1)],
    );
    await tester.runAsync(() async {
      await Hive.box<WorkoutPlan>(HiveService.plansBox).put(plan.id, plan);
      await hiveHarness.prepareTraining([plan]);
    });
    final sessions = _RecordingSessions();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
          ChangeNotifierProvider<WorkoutSessionProvider>.value(value: sessions),
        ],
        child: MaterialApp(home: WorkoutScreen(plan: plan, planIndex: 0)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add exercise'));
    await tester.pumpAndSettle();
    expect(find.text('Add exercises'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Search exercises'),
      'lat pulldown',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lat Pulldown'));
    await tester.pump();

    await tester.tap(find.text('Done'));
    await pumpWithStorage(tester);
    final saved = sessions.saved;
    expect(saved, isNotNull);
    expect(
      saved!.exercises.map((exercise) => exercise.name),
      contains('Lat Pulldown'),
    );

    expect(tester.takeException(), isNull);
  });
}

class _RecordingSessions extends WorkoutSessionProvider {
  WorkoutSession? saved;

  @override
  Future<void> upsertSession(WorkoutSession session) async {
    saved = session;
  }
}
