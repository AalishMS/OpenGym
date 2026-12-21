import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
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
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/workout/workout_day_actions.dart';
import 'package:gymapp/widgets/workout/workout_plan_page.dart';
import 'package:hive_ce/hive_ce.dart';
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
    GoogleFonts.config.allowRuntimeFetching = false;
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
  for (final includeAll in [false, true]) {
    testWidgets('tap a set and finish with includeAll=$includeAll', (
      tester,
    ) async {
      await tester.runAsync(harness.open);
      try {
        final plan = WorkoutPlan(
          id: 'check-sets',
          name: 'Push',
          exercises: [ExerciseTemplate(name: 'Bench Press', sets: 2)],
        );
        await tester.runAsync(() async {
          await HiveService.putSessionRaw(
            WorkoutSession(
              id: 'pending',
              planId: plan.id,
              planName: plan.name,
              date: DateTime(2026),
              isCompleted: false,
              startedAt: DateTime(2026),
              durationSeconds: 90,
              exercises: [
                Exercise(
                  name: 'Bench Press',
                  sets: [
                    gym.Set(weight: 60, reps: 8, done: false),
                    gym.Set(weight: 80, reps: 5, done: false),
                  ],
                ),
              ],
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
                create: (_) => _Sessions(),
              ),
            ],
            child: MaterialApp(home: WorkoutScreen(plan: plan, planIndex: 0)),
          ),
        );
        await pumpWithStorage(tester);
        await tester.tap(find.byKey(const ValueKey('set-done-0')));
        await pumpWithStorage(tester);
        final draft = HiveService.getSessionById('pending')!;
        expect(draft.exercises.single.sets.map((s) => s.done), [true, false]);
        await tester.tap(find.byKey(const ValueKey('finish-workout')));
        await tester.pumpAndSettle();
        // Only the ticked sets is the filled default; all is the second.
        expect(find.widgetWithText(FilledButton, 'Log 1 set'), findsOneWidget);
        expect(
          find.widgetWithText(OutlinedButton, 'Log all 2'),
          findsOneWidget,
        );
        await tester.tap(find.text(includeAll ? 'Log all 2' : 'Log 1 set'));
        await pumpWithStorage(tester);
        expect(find.byType(WorkoutSummaryScreen), findsOneWidget);
        final log = HiveService.getSessionById('pending')!;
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

  /// Opens a draft of [exercises] in the workout screen.
  Future<void> openDraft(
    WidgetTester tester,
    List<Exercise> exercises, {
    Size size = const Size(400, 800),
    double scale = 1,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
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
          startedAt: DateTime(2026),
          durationSeconds: 90,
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
            create: (_) => _Sessions(),
          ),
        ],
        child: MaterialApp(
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
          home: WorkoutScreen(plan: plan, planIndex: 0),
        ),
      ),
    );
    await pumpWithStorage(tester);
  }

  gym.Set done(double weight, int reps) =>
      gym.Set(weight: weight, reps: reps, done: true);
  gym.Set planned(double weight, int reps) =>
      gym.Set(weight: weight, reps: reps, done: false);

  group('finish asks which sets only when some are ticked', () {
    for (final ticked in ['none', 'all']) {
      testWidgets('$ticked ticked: the plain confirm logs every set', (
        tester,
      ) async {
        await tester.runAsync(harness.open);
        try {
          await openDraft(tester, [
            Exercise(
              name: 'Bench Press',
              sets:
                  ticked == 'all'
                      ? [done(60, 8), done(80, 5)]
                      : [planned(60, 8), planned(80, 5)],
            ),
          ]);
          await tester.tap(find.byKey(const ValueKey('finish-workout')));
          await tester.pumpAndSettle();
          expect(find.text('Log workout?'), findsOneWidget);
          expect(find.text('01:30 · 2 sets'), findsOneWidget);
          expect(find.textContaining('marked done'), findsNothing);
          expect(
            find.byKey(const ValueKey('finish-performed-only')),
            findsNothing,
          );
          final log = find.byKey(const ValueKey('finish-log'));
          expect(tester.widget(log), isA<FilledButton>());
          expect(
            find.descendant(of: log, matching: find.text('Log workout')),
            findsOneWidget,
          );
          expect(find.text('Cancel'), findsOneWidget);
          await tester.tap(log);
          await pumpWithStorage(tester);
          final logged = HiveService.getSessionById('day')!;
          expect(logged.isCompleted, isTrue);
          expect(logged.exercises.single.sets.map((s) => s.weight), [60, 80]);
          expect(tester.takeException(), isNull);
        } finally {
          await closeStorageWithFrames(tester, harness.close);
        }
      });
    }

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
        await pumpWithStorage(tester);
        final logged = HiveService.getSessionById('day')!;
        expect(logged.isCompleted, isTrue);
        expect(logged.exercises.single.sets.map((s) => s.reps), [8, 6]);
        expect(tester.takeException(), isNull);
      } finally {
        await closeStorageWithFrames(tester, harness.close);
      }
    });

    testWidgets('a mix makes the ticked sets the filled default, and three '
        'actions fit a 320dp phone at 1.3x text', (tester) async {
      await tester.runAsync(harness.open);
      try {
        await openDraft(
          tester,
          [
            Exercise(name: 'Bench Press', sets: [done(60, 8), planned(80, 5)]),
            Exercise(name: 'Dips', sets: [planned(0, 10)]),
          ],
          size: const Size(320, 640),
          scale: 1.3,
        );
        await tester.tap(find.byKey(const ValueKey('finish-workout')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.text('1 of 3 sets marked done. The rest stay planned.'),
          findsOneWidget,
        );
        final performed = find.byKey(const ValueKey('finish-performed-only'));
        expect(tester.widget(performed), isA<FilledButton>());
        expect(
          find.descendant(of: performed, matching: find.text('Log 1 set')),
          findsOneWidget,
        );
        final all = find.byKey(const ValueKey('finish-log'));
        expect(tester.widget(all), isA<OutlinedButton>());
        expect(
          find.descendant(of: all, matching: find.text('Log all 3')),
          findsOneWidget,
        );
        expect(find.text('Cancel'), findsOneWidget);
        final dialog = tester.getRect(find.byType(AlertDialog));
        for (final action in [performed, all, find.text('Cancel')]) {
          expect(dialog.contains(tester.getRect(action).topLeft), isTrue);
          expect(dialog.contains(tester.getRect(action).bottomRight), isTrue);
        }
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(HiveService.getSessionById('day')!.isCompleted, isFalse);
      } finally {
        await closeStorageWithFrames(tester, harness.close);
      }
    });
  });

  testWidgets('Mark all sets done is in the exercise menu while rows wait', (
    tester,
  ) async {
    await tester.runAsync(harness.open);
    try {
      await openDraft(tester, [
        Exercise(name: 'Bench Press', sets: [done(60, 8), planned(80, 5)]),
        Exercise(name: 'Dips', sets: [done(0, 10)]),
      ]);
      // Under the table there is only Add set.
      expect(find.textContaining('sets done'), findsNothing);
      await tester.tap(find.byTooltip('Exercise actions for Dips'));
      await tester.pumpAndSettle();
      expect(find.text('Mark all sets done'), findsNothing);
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Exercise actions for Bench Press'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mark all sets done'));
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
      expect(
        HiveService.getSessionById(
          'day',
        )!.exercises.first.sets.map((s) => s.done),
        [true, true],
      );
      expect(find.text('Bench Press marked done'), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Undo'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await closeStorageWithFrames(tester, harness.close);
    }
  });

  testWidgets('a today-only Undo is readable, times out and leaves with the '
      'log, and a late one changes nothing', (tester) async {
    await tester.runAsync(harness.open);
    try {
      await openDraft(tester, [
        Exercise(name: 'Overhead Press', sets: [planned(40, 8)]),
        Exercise(name: 'Bench Press', sets: [done(60, 8)]),
      ]);
      Future<void> doLater(String name) async {
        await tester.tap(find.byTooltip('Exercise actions for $name'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Do later'));
        await pumpWithStorage(tester);
        await tester.pumpAndSettle();
      }

      await doLater('Overhead Press');
      final message = find.text('Overhead Press moved to the end for later');
      expect(message, findsOneWidget);
      final action = tester.widget<SnackBarAction>(find.byType(SnackBarAction));
      expect(
        action.textColor,
        accentColor(tester.element(find.byType(SnackBar))),
      );
      // It goes on its own.
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(message, findsNothing);

      await doLater('Bench Press');
      final again = find.text('Bench Press moved to the end for later');
      expect(again, findsOneWidget);
      final late = tester.widget<SnackBarAction>(find.byType(SnackBarAction));
      final controller =
          (tester.state(find.byType(WorkoutPlanPage)) as WorkoutDayActions)
              .workout;
      final before = controller.currentSession();
      final after = before.copyWith(exercises: [...before.exercises.reversed]);

      await tester.tap(find.byKey(const ValueKey('finish-workout')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('finish-performed-only')));
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutSummaryScreen), findsOneWidget);
      expect(again, findsNothing);
      expect(find.byType(SnackBarAction), findsNothing);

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

  for (final fails in [false, true]) {
    testWidgets(
      fails
          ? 'failed completion keeps draft and shows no summary'
          : 'visible finish logs once and closes to completed workout',
      (tester) async {
        await tester.runAsync(harness.open);
        try {
          final plan = WorkoutPlan(
            id: 'finish-plan',
            name: 'Push',
            exercises: [ExerciseTemplate(name: 'Bench press', sets: 1)],
          );
          await tester.runAsync(() async {
            await Hive.box<WorkoutSession>(HiveService.sessionsBox).put(
              'draft',
              WorkoutSession(
                id: 'draft',
                planId: plan.id,
                planName: plan.name,
                date: DateTime(2026, 1, 1),
                isCompleted: false,
                startedAt: DateTime(2026, 1, 1),
                durationSeconds: 90,
                exercises: [
                  Exercise(
                    name: 'Bench press',
                    sets: [gym.Set(weight: 50, reps: 5)],
                  ),
                ],
              ),
            );
            await harness.prepareTraining([plan]);
          });
          final sessions = _Sessions();
          await tester.pumpWidget(
            MultiProvider(
              providers: [
                ChangeNotifierProvider<WorkoutPlanProvider>(
                  create: (_) => _Plans(plan),
                ),
                ChangeNotifierProvider<WorkoutSessionProvider>.value(
                  value: sessions,
                ),
              ],
              child: MaterialApp(home: WorkoutScreen(plan: plan, planIndex: 0)),
            ),
          );
          await pumpWithStorage(tester);
          sessions.fail = fails;
          final finish = find.byKey(const ValueKey('finish-workout'));
          expect(finish, findsOneWidget);
          await tester.tap(finish);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Log workout'));
          await pumpWithStorage(tester);
          expect(
            find.byType(WorkoutSummaryScreen),
            fails ? findsNothing : findsOneWidget,
          );
          expect(HiveService.getSessionById('draft')!.isCompleted, !fails);
          if (!fails) {
            await tester.tap(find.byKey(const ValueKey('summary-done')));
            await tester.pumpAndSettle();
            expect(finish, findsNothing);
            expect(find.byType(WorkoutSummaryScreen), findsNothing);
          }
          expect(tester.takeException(), isNull);
        } finally {
          await closeStorageWithFrames(tester, harness.close);
        }
      },
    );
  }
}
