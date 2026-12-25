import 'package:flutter/material.dart' hide Split;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/navigation/workout_destination.dart';
import 'package:gymapp/providers/workout_controller.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/utils/training_block_identity.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

const _deleted = 'This workout was deleted on another device.';

/// The open workout's row changes in storage while it is being edited.
void main() {
  final harness = HiveTestHarness();
  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(
            'com.aalishms.opengym/workout_timer_notification',
          ),
          (_) async => null,
        );
  });
  setUp(harness.open);

  Future<WorkoutPlan> seed() async {
    final plan = WorkoutPlan(
      id: 'p',
      name: 'Push',
      exercises: [ExerciseTemplate(name: 'Bench Press', sets: 2)],
    );
    final started = DateTime.now().subtract(const Duration(minutes: 30));
    await HiveService.putPlanRaw(plan);
    await HiveService.putSessionRaw(
      WorkoutSession(
        id: 'draft',
        planId: 'p',
        planName: 'Push',
        date: started,
        startedAt: started,
        timerStartedAt: started,
        durationSeconds: 0,
        isCompleted: false,
        exercises: [
          Exercise(
            name: 'Bench Press',
            sets: [
              for (var i = 0; i < 2; i++)
                gym.Set(weight: 60, reps: 5, done: false),
            ],
          ),
        ],
      ),
    );
    await harness.prepareTraining([plan]);
    return HiveService.getPlanById('p')!;
  }

  WorkoutSession stored() => HiveService.getSessionById('draft')!;

  /// As a pull stores a row, which replaces the object.
  Future<void> arrives(WorkoutSession row) => HiveService.putSessionRaw(row);

  group('the draft', () {
    tearDown(harness.close);
    late List<String> messages;
    late int closed;

    Future<WorkoutController> open() async {
      final plan = await seed();
      messages = [];
      closed = 0;
      final sessions = WorkoutSessionProvider();
      addTearDown(sessions.dispose);
      final controller = WorkoutController(
        plan: plan,
        destination: WorkoutDestination.week(
          'p',
          legacyTrainingWeekId(plan.splitId!, 1),
        ),
        weightUnit: () => 'kg',
        sessions: () => sessions,
        showMessage: messages.add,
        confirmPauseOther: (_) async => false,
        onDeletedElsewhere: () => closed++,
      );
      addTearDown(controller.dispose);
      return controller;
    }

    test('says once that it was deleted, and keeps the deletion', () async {
      final workout = await open();
      expect(workout.currentSession().id, 'draft');
      await arrives(stored().copyWith(deletedAt: DateTime.now()));
      workout.changeSetValues(0, 0, 105, 5);
      workout.toggleSet(0, 0, true);
      await workout.pendingSave;
      workout.changeSetValues(0, 1, 105, 5);
      expect(messages, [_deleted]);
      expect(closed, 1);
      expect(stored().deletedAt, isNotNull);
      expect(stored().exercises.single.sets.first.weight, 60);
    });

    test('only says so when the screen is already leaving', () async {
      final workout = await open();
      workout.changeSetValues(0, 0, 105, 5);
      await arrives(stored().copyWith(deletedAt: DateTime.now()));
      var left = 0;
      await workout.saveBeforeNavigation(() => left++, leavesScreen: true);
      expect(messages, [_deleted]);
      expect((left, closed), (1, 0));
    });

    test('a pause from the notification outlives an unsaved edit', () async {
      final workout = await open();
      workout.changeSetValues(0, 0, 105, 5);
      await arrives(
        stored().copyWith(timerStartedAt: null, durationSeconds: 1800),
      );
      workout.reloadFromSessions();
      expect(await workout.autoSave(), isTrue);
      expect(stored().isTimerRunning, isFalse);
      expect(stored().durationSeconds, 1800);
      expect(stored().exercises.single.sets.first.weight, 105);
      expect(workout.currentSession().isTimerRunning, isFalse);
    });

    test(
      'a timer started elsewhere keeps its start with an edit made here',
      () async {
        final workout = await open();
        final started = stored().startedAt!;
        await arrives(
          stored().copyWith(
            startedAt: null,
            timerStartedAt: null,
            date: DateTime(2026, 5, 1),
          ),
        );
        workout.reloadFromSessions();
        expect(workout.currentSession().hasStarted, isFalse);
        workout.changeSetValues(0, 0, 105, 5);
        await arrives(
          stored().copyWith(
            startedAt: started,
            timerStartedAt: started,
            date: started,
          ),
        );
        expect(await workout.autoSave(), isTrue);
        expect(stored().startedAt, started);
        expect(stored().date, started);
        expect(stored().isTimerRunning, isTrue);
        expect(stored().exercises.single.sets.first.weight, 105);
      },
    );

    test('a workout finished elsewhere is not discarded here', () async {
      final workout = await open();
      final draft = workout.currentSession();
      await arrives(stored().copyWith(isCompleted: true));
      await workout.discard(draft);
      expect(stored().deletedAt, isNull);
      expect(workout.currentSession().isCompleted, isTrue);
      expect(messages, ['This workout was finished on another device.']);
    });
  });

  testWidgets('the workout screen closes and says why', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 880);
    addTearDown(tester.view.reset);
    try {
      late WorkoutPlan plan;
      await tester.runAsync(() async => plan = await seed());
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
            ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
          ],
          child: MaterialApp(
            home: Builder(
              builder:
                  (context) => Scaffold(
                    body: TextButton(
                      onPressed:
                          () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder:
                                  (_) => WorkoutScreen(
                                    plan: plan,
                                    planIndex: 0,
                                    destination: WorkoutDestination.week(
                                      'p',
                                      legacyTrainingWeekId(plan.splitId!, 1),
                                    ),
                                  ),
                            ),
                          ),
                      child: const Text('Home page'),
                    ),
                  ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Home page'));
      await pumpWithStorage(tester);
      await tester.runAsync(
        () => arrives(stored().copyWith(deletedAt: DateTime.now())),
      );
      await tester.tap(find.bySemanticsLabel('Set 1 Kg').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('8').last);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Close keypad'));
      await pumpWithStorage(tester);
      expect(find.byType(WorkoutScreen), findsNothing);
      expect(find.text('Home page'), findsOneWidget);
      expect(find.text(_deleted), findsOneWidget);
      expect(stored().deletedAt, isNotNull);
    } finally {
      await closeStorageWithFrames(tester, harness.close);
    }
  });
}
