import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import 'package:gymapp/utils/training_block_identity.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

const _lifts = [
  'Bench Press',
  'Squat',
  'Overhead Press',
  'Deadlift',
  'Bicep Curl',
  'Lat Pulldown',
  'Leg Press',
  'Lateral Raise',
];

/// What is on disk while a set is being typed, not only after the keypad
/// closes.
void main() {
  final harness = HiveTestHarness();

  void workoutTest(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(400, 880);
        addTearDown(tester.view.reset);
        try {
          await body(tester);
        } finally {
          await closeStorageWithFrames(tester, harness.close);
        }
      });

  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });
  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(
            'com.aalishms.opengym/workout_timer_notification',
          ),
          (_) async => null,
        );
    await harness.open();
  });

  Future<void> openWorkout(
    WidgetTester tester, {
    bool completed = false,
  }) async {
    final plan = WorkoutPlan(
      id: 'p',
      name: 'Full body',
      exercises: [
        for (final name in _lifts)
          ExerciseTemplate(
            name: name,
            sets: 3,
            setTargets: [
              for (var i = 0; i < 3; i++) SetTemplate(weight: 60, reps: 5),
            ],
          ),
      ],
    );
    await tester.runAsync(() async {
      await HiveService.putPlanRaw(plan.copyWith());
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: 'draft',
          planId: 'p',
          planName: 'Full body',
          date: DateTime.now(),
          startedAt: DateTime.now(),
          timerStartedAt: completed ? null : DateTime.now(),
          durationSeconds: 0,
          isCompleted: completed,
          exercises: [
            for (final name in _lifts)
              Exercise(
                name: name,
                sets: [
                  for (var i = 0; i < 3; i++)
                    gym.Set(
                      weight: 60,
                      reps: 5,
                      done: completed ? null : false,
                    ),
                ],
              ),
          ],
        ),
      );
      await harness.prepareTraining([plan]);
    });
    final stored = HiveService.getPlanById('p')!;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
          ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
        ],
        child: MaterialApp(
          home: WorkoutScreen(
            plan: stored,
            planIndex: 0,
            destination: WorkoutDestination.week(
              'p',
              legacyTrainingWeekId(stored.splitId!, 1),
            ),
          ),
        ),
      ),
    );
    await pumpWithStorage(tester);
  }

  WorkoutSession stored() => HiveService.getSessionById('draft')!;
  gym.Set firstSet() => stored().exercises.first.sets.first;

  Future<void> typeEighty(WidgetTester tester) async {
    await tester.tap(find.bySemanticsLabel('Set 1 Kg').first);
    await tester.pumpAndSettle();
    for (final key in ['8', '0']) {
      await tester.tap(find.text(key).last);
      await tester.pumpAndSettle();
    }
  }

  Future<void> goTo(WidgetTester tester, List<AppLifecycleState> states) async {
    for (final state in states) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }
    // Coming back starts the account's refresh timer, which outlives a test.
    Supabase.instance.client.auth.stopAutoRefresh();
  }

  const leaving = [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ];
  const returning = [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ];

  workoutTest('a set being typed is stored when the app leaves the screen', (
    tester,
  ) async {
    await openWorkout(tester);
    await typeEighty(tester);
    expect(firstSet().weight, 60);
    await goTo(tester, leaving);
    await pumpUntil(tester, () => firstSet().weight != 60);
    expect(firstSet().weight, 80);
    // Still being entered: closing the keypad is what marks it done.
    expect(firstSet().performed, isFalse);

    await goTo(tester, returning);
    await pumpWithStorage(tester);
    await tester.tap(find.bySemanticsLabel('Close keypad'));
    await pumpWithStorage(tester);
    expect(firstSet().weight, 80);
    expect(firstSet().performed, isTrue);
  });

  workoutTest('a correction to a logged workout is stored when the app '
      'leaves the screen', (tester) async {
    await openWorkout(tester, completed: true);
    await typeEighty(tester);
    await goTo(tester, leaving);
    await pumpUntil(tester, () => firstSet().weight != 60);
    expect(firstSet().weight, 80);
    expect(stored().isCompleted, isTrue);
    await goTo(tester, returning);
    await pumpWithStorage(tester);
  });

  workoutTest('a set typed before scrolling on is stored and marked done', (
    tester,
  ) async {
    await openWorkout(tester);
    await typeEighty(tester);
    for (var i = 0; i < 6; i++) {
      await tester.dragFrom(const Offset(200, 420), const Offset(0, -300));
      await pumpWithStorage(tester);
    }
    expect(
      find.text('Bench Press', skipOffstage: false).evaluate(),
      isEmpty,
      reason: 'The exercise must have left the list for this to mean anything.',
    );
    expect(find.bySemanticsLabel('Close keypad'), findsNothing);
    expect(firstSet().weight, 80);
    expect(firstSet().performed, isTrue);
    // Only the set that was typed.
    expect(
      [
        for (final e in stored().exercises)
          for (final set in e.sets) set.performed,
      ].where((done) => done),
      hasLength(1),
    );
  });
}
