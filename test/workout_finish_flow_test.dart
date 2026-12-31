import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/screens/workout_summary_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/widgets/workout/workout_day_actions.dart';
import 'package:gymapp/widgets/workout/workout_plan_page.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

class _Plans extends WorkoutPlanProvider {
  final WorkoutPlan plan;
  _Plans(this.plan);
  @override
  List<WorkoutPlan> get plans => [plan];
}

class _Sessions extends WorkoutSessionProvider {
  bool fail = false;
  @override
  Future<void> upsertSession(WorkoutSession session) async {
    if (fail) throw StateError('disk unavailable');
    await super.upsertSession(session);
  }
}

void main() {
  final harness = HiveTestHarness();
  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      // The deep-link observer listens on the app_links channel, which has no
      // test plugin. Its MissingPluginException arrives asynchronously and
      // lands in whichever test is running, failing takeException() below.
      authOptions: const FlutterAuthClientOptions(detectSessionInUri: false),
    );
  });

  /// Opens a draft of [exercises] in the workout screen.
  Future<void> openDraft(
    WidgetTester tester,
    List<Exercise> exercises, {
    _Sessions? sessions,
    bool timed = true,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    // The timer notification has no plugin in tests.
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
    final plan = WorkoutPlan(
      id: 'day-plan',
      name: 'Push',
      exercises: [
        for (final e in exercises)
          ExerciseTemplate(name: e.name, sets: e.sets.length),
      ],
    );
    await tester.runAsync(() async {
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: 'day',
          planId: plan.id,
          planName: plan.name,
          date: DateTime(2026),
          isCompleted: false,
          startedAt: timed ? DateTime(2026) : null,
          durationSeconds: timed ? 90 : null,
          exercises: exercises,
        ),
      );
      await harness.prepareTraining([plan]);
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<WorkoutPlanProvider>(
            create: (_) => _Plans(plan),
          ),
          ChangeNotifierProvider<WorkoutSessionProvider>(
            create: (_) => sessions ?? _Sessions(),
          ),
        ],
        child: MaterialApp(home: WorkoutScreen(plan: plan, planIndex: 0)),
      ),
    );
    await pumpWithStorage(tester);
  }

  gym.Set done(double weight, int reps) =>
      gym.Set(weight: weight, reps: reps, done: true);
  gym.Set planned(double weight, int reps) =>
      gym.Set(weight: weight, reps: reps, done: false);

  for (final includeAll in [false, true]) {
    testWidgets('with some sets ticked, '
        '${includeAll ? 'Log all logs every set' : 'only those are logged'}', (
      tester,
    ) async {
      await tester.runAsync(harness.open);
      try {
        await openDraft(tester, [
          Exercise(name: 'Bench Press', sets: [planned(60, 8), planned(80, 5)]),
        ]);
        await tester.tap(find.byKey(const ValueKey('set-done-0')));
        await pumpWithStorage(tester);
        final draft = HiveService.getSessionById('day')!;
        expect(draft.exercises.single.sets.map((s) => s.done), [true, false]);
        await tester.tap(find.byKey(const ValueKey('finish-workout')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(includeAll ? 'Log all 2' : 'Log 1 set'));
        await pumpUntil(
          tester,
          () => find.byType(WorkoutSummaryScreen).evaluate().isNotEmpty,
        );
        expect(find.byType(WorkoutSummaryScreen), findsOneWidget);
        final log = HiveService.getSessionById('day')!;
        expect(log.isCompleted, isTrue);
        final lift = log.exercises.single;
        expect(lift.sets.map((s) => s.weight), includeAll ? [60, 80] : [60]);
        expect(lift.unperformed?.single.weight, includeAll ? null : 80);
        expect(tester.takeException(), isNull);
      } finally {
        await closeStorageWithFrames(tester, harness.close);
      }
    });
  }

  testWidgets('a workout is finished without its timer once a set is done', (
    tester,
  ) async {
    await tester.runAsync(harness.open);
    try {
      await openDraft(tester, timed: false, [
        Exercise(name: 'Bench Press', sets: [planned(60, 8)]),
      ]);
      final finish = find.byKey(const ValueKey('finish-workout'));
      expect(finish, findsNothing, reason: 'it was only opened');

      final opened = DateTime.now();
      await tester.tap(find.byKey(const ValueKey('set-done-0')));
      await pumpWithStorage(tester);
      await tester.tap(finish);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('finish-log')));
      await pumpUntil(
        tester,
        () => HiveService.getSessionById('day')!.isCompleted,
      );
      final log = HiveService.getSessionById('day')!;
      expect(log.exercises.single.sets.single.weight, 60);
      expect(log.durationSeconds, isNull);
      // The draft was opened long before; it is logged when it was done.
      expect(log.date.isBefore(opened), isFalse);
      expect(tester.takeException(), isNull);
    } finally {
      await closeStorageWithFrames(tester, harness.close);
    }
  });

  testWidgets(
    'a finish that fails to save keeps the draft and can be retried',
    (tester) async {
      await tester.runAsync(harness.open);
      try {
        final sessions = _Sessions();
        await openDraft(tester, [
          Exercise(name: 'Bench Press', sets: [gym.Set(weight: 50, reps: 5)]),
        ], sessions: sessions);
        final finish = find.byKey(const ValueKey('finish-workout'));
        for (final fails in [true, false]) {
          sessions.fail = fails;
          await tester.tap(finish);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Log workout'));
          await pumpUntil(
            tester,
            () =>
                find.byType(WorkoutSummaryScreen).evaluate().isNotEmpty ||
                fails,
          );
          await pumpWithStorage(tester);
          expect(
            find.byType(WorkoutSummaryScreen),
            fails ? findsNothing : findsOneWidget,
          );
          expect(HiveService.getSessionById('day')!.isCompleted, !fails);
        }
        await tester.tap(find.byKey(const ValueKey('summary-done')));
        await tester.pumpAndSettle();
        expect(finish, findsNothing);
        expect(find.byType(WorkoutSummaryScreen), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await closeStorageWithFrames(tester, harness.close);
      }
    },
  );

  group('finishing', () {
    testWidgets('with no set ticked, the plain confirm logs every set', (
      tester,
    ) async {
      await tester.runAsync(harness.open);
      try {
        await openDraft(tester, [
          Exercise(name: 'Bench Press', sets: [planned(60, 8), planned(80, 5)]),
        ]);
        await tester.tap(find.byKey(const ValueKey('finish-workout')));
        await tester.pumpAndSettle();
        expect(find.text('Log workout?'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('finish-performed-only')),
          findsNothing,
        );
        final log = find.byKey(const ValueKey('finish-log'));
        await tester.tap(log);
        await pumpUntil(
          tester,
          () => HiveService.getSessionById('day')!.isCompleted,
        );
        final logged = HiveService.getSessionById('day')!;
        expect(logged.isCompleted, isTrue);
        expect(logged.exercises.single.sets.map((s) => s.weight), [60, 80]);
        expect(tester.takeException(), isNull);
      } finally {
        await closeStorageWithFrames(tester, harness.close);
      }
    });

    testWidgets('a set still in the keypad at Finish is counted as done', (
      tester,
    ) async {
      await tester.runAsync(harness.open);
      try {
        await openDraft(tester, [
          Exercise(name: 'Bench Press', sets: [done(60, 8), planned(80, 5)]),
        ]);
        await tester.tap(find.bySemanticsLabel('Set 2 Reps'));
        await pumpWithStorage(tester);
        await tester.tap(find.widgetWithText(TextButton, '6').last);
        await pumpWithStorage(tester);
        // Straight to Finish with the keys still on set 2: it was entered,
        // so nothing is left to ask about.
        await tester.tap(find.byKey(const ValueKey('finish-workout')));
        await pumpWithStorage(tester);
        await tester.pumpAndSettle();
        expect(find.text('Log workout?'), findsOneWidget);
        expect(find.textContaining('marked done'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('finish-log')));
        await pumpUntil(
          tester,
          () => HiveService.getSessionById('day')!.isCompleted,
        );
        final logged = HiveService.getSessionById('day')!;
        expect(logged.isCompleted, isTrue);
        expect(logged.exercises.single.sets.map((s) => s.reps), [8, 6]);
        expect(tester.takeException(), isNull);
      } finally {
        await closeStorageWithFrames(tester, harness.close);
      }
    });
  });

  testWidgets('an Undo pressed after the workout is logged changes nothing', (
    tester,
  ) async {
    await tester.runAsync(harness.open);
    try {
      await openDraft(tester, [
        Exercise(name: 'Bench Press', sets: [done(60, 8)]),
        Exercise(name: 'Overhead Press', sets: [planned(40, 8)]),
      ]);
      await tester.tap(find.byTooltip('Exercise actions for Bench Press'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Do later'));
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
      final late = tester.widget<SnackBarAction>(find.byType(SnackBarAction));
      final controller =
          (tester.state(find.byType(WorkoutPlanPage)) as WorkoutDayActions)
              .workout;
      final before = controller.currentSession();
      final after = before.copyWith(exercises: [...before.exercises.reversed]);

      await tester.tap(find.byKey(const ValueKey('finish-workout')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('finish-performed-only')));
      await pumpUntil(
        tester,
        () => find.byType(WorkoutSummaryScreen).evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutSummaryScreen), findsOneWidget);

      // An Undo pressed after the log, from the snackbar or straight on the
      // controller, leaves the log as it was.
      final logged = HiveService.getSessionById('day')!;
      expect(logged.isCompleted, isTrue);
      late.onPressed();
      controller.undo(after, after: controller.currentSession());
      await pumpWithStorage(tester);
      final still = HiveService.getSessionById('day')!;
      expect(still.isCompleted, isTrue);
      expect(
        still.exercises.map((e) => e.name),
        logged.exercises.map((e) => e.name),
      );
      expect(controller.currentSession().isCompleted, isTrue);
      expect(tester.takeException(), isNull);
    } finally {
      await closeStorageWithFrames(tester, harness.close);
    }
  });
}
