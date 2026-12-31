import 'dart:async';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/app_shell.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/navigation/app_navigation_observer.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/providers/update_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/screens/plan_editor_screen.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/home/home_plan_row.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

void main() {
  final hive = HiveTestHarness();
  const channel = MethodChannel(
    'com.aalishms.opengym/workout_timer_notification',
  );
  late WorkoutPlan plan;
  late WorkoutSession session;

  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test',
    );
  });
  tearDownAll(hive.close);
  setUp(() async {
    await hive.open(includeSplits: true);
    await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
    plan = WorkoutPlan(
      id: 'push',
      name: 'Push',
      exercises: [
        ExerciseTemplate(
          name: 'Bench Press',
          sets: 1,
          setTargets: [SetTemplate(reps: 8, weight: 50)],
        ),
      ],
    );
    session = WorkoutSession(
      id: 'draft',
      planId: plan.id,
      planName: plan.name,
      date: DateTime(2026),
      isCompleted: false,
      startedAt: DateTime(2026),
      durationSeconds: 60,
      exercises: [
        Exercise(
          name: 'Bench Press',
          exerciseId: 'builtin:bench-press',
          sets: [gym.Set(reps: 8, weight: 50)],
        ),
      ],
    );
    await HiveService.putPlanRaw(plan);
    await HiveService.putSessionRaw(session);
  });

  /// Home's row for the plan, which opens its workout without starting it.
  Finder planRow() => find.descendant(
    of: find.byType(HomePlanRow),
    matching: find.text('Push'),
  );

  void workoutTest(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        try {
          await body(tester);
        } finally {
          await closeStorageWithFrames(tester, hive.close);
        }
      });

  Future<void> openShell(
    WidgetTester tester, {
    WorkoutSessionProvider? sessions,
    Map<String, Object?>? timerSnapshot,
  }) async {
    await tester.runAsync(
      () => hive.prepareTraining(HiveService.getAllPlansRaw()),
    );
    plan = HiveService.getPlanById(plan.id!)!;
    session = HiveService.getSessionById(session.id!)!;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'snapshot' ? timerSnapshot : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => SplitProvider(userIdProvider: () => null),
          ),
          ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
          ChangeNotifierProvider<WorkoutSessionProvider>(
            create: (_) => sessions ?? WorkoutSessionProvider(),
          ),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
          ChangeNotifierProvider(create: (_) => UpdateProvider()),
        ],
        child: MaterialApp(
          navigatorObservers: [AppNavigationObserver()],
          theme: buildTheme(const Color(0xFF00A2FF), Brightness.light),
          home: const AppShell(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> notify(
    WidgetTester tester,
    int revision, {
    bool stop = false,
    bool settle = true,
  }) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('notificationIntent', {
          'action': stop ? 'stop' : 'open',
          'snapshot': {
            'sessionId': session.id,
            'planId': plan.id,
            'splitId': session.splitId,
            'planName': plan.name,
            'weekNumber': 1,
            'accumulatedSeconds': 60,
            'running': false,
            'actionRevision': revision,
            'pendingStop': stop,
          },
        }),
      ),
      (_) {},
    );
    if (settle) await tester.pumpAndSettle();
  }

  // The native snapshot carries whole milliseconds; Hive keeps microseconds.
  for (final (name, accumulated, rewrites) in [
    ('an unchanged timer is not rewritten on relaunch', 60, false),
    ('a timer that really changed is saved on relaunch', 90, true),
  ]) {
    workoutTest(name, (tester) async {
      final started = DateTime(2026, 1, 1, 10, 0, 0, 123, 456);
      await tester.runAsync(
        () => HiveService.putSessionRaw(
          session.copyWith(timerStartedAt: started, durationSeconds: 60),
        ),
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await openShell(
          tester,
          timerSnapshot: {
            'sessionId': 'draft',
            'planId': 'push',
            'planName': 'Push',
            'weekNumber': 1,
            'accumulatedSeconds': accumulated,
            'runningSinceMillis': started.millisecondsSinceEpoch,
            'running': true,
            'actionRevision': 1,
            'pendingStop': false,
          },
        );
        await pumpWithStorage(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }

      final saved = HiveService.getSessionById('draft')!;
      expect(saved.durationSeconds, accumulated);
      expect(saved.dirty == true, rewrites);
      expect(saved.updatedAt != null, rewrites);
    });
  }

  Finder allWorkouts() => find.byType(WorkoutScreen, skipOffstage: false);

  workoutTest(
    'a workout opened from the notification waits for a save in progress',
    (tester) async {
      await openShell(tester);
      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(AppShell)),
          barrierDismissible: false,
          builder:
              (dialogContext) => PopScope(
                canPop: false,
                child: AlertDialog(
                  title: const Text('Saving split'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialogContext),
                      child: const Text('Complete'),
                    ),
                  ],
                ),
              ),
        ),
      );
      await tester.pumpAndSettle();
      await notify(tester, 1);
      expect(find.text('Saving split'), findsOneWidget);
      expect(allWorkouts(), findsNothing);
      await tester.tap(find.text('Complete'));
      await tester.pumpAndSettle();
      expect(allWorkouts(), findsOneWidget);
    },
  );

  workoutTest('stop confirmation waits for the visible workout autosave', (
    tester,
  ) async {
    session = session.copyWith(
      exercises: [
        Exercise(name: 'Bench Press', sets: [gym.Set(reps: 8, weight: 50)]),
      ],
    );
    await tester.runAsync(() => HiveService.putSessionRaw(session));
    final sessions = _PendingSessions();
    await openShell(tester, sessions: sessions);
    await tester.tap(planRow());
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Add set'));
    await tester.pump();
    await notify(tester, 1, stop: true, settle: false);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Log workout?'), findsNothing);
    sessions.pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('Log workout?'), findsOneWidget);
    expect(allWorkouts(), findsOneWidget);
  });

  workoutTest('repeated notification opens leave one workout route', (
    tester,
  ) async {
    await openShell(tester);
    await notify(tester, 1);
    expect(allWorkouts(), findsOneWidget);
    await notify(tester, 2);
    expect(allWorkouts(), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(allWorkouts(), findsNothing);
    expect(find.text('Start workout'), findsOneWidget);
  });

  workoutTest('Done on a logged workout goes Home, whatever tab it was '
      'resumed from', (tester) async {
    await tester.runAsync(
      () => HiveService.putSessionRaw(
        session.copyWith(timerStartedAt: DateTime.now()),
      ),
    );
    await openShell(tester);
    await tester.tap(find.text('Stats'));
    await tester.pumpAndSettle();
    expect(find.text('Your plans'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('active-workout-bar')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('finish-workout')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('finish-log')));
    final done = find.byKey(const ValueKey('summary-done'));
    await pumpUntil(tester, () => done.evaluate().isNotEmpty);
    await pumpWithStorage(tester);
    await tester.tap(done);
    await tester.pumpAndSettle();
    expect(allWorkouts(), findsNothing);
    expect(done, findsNothing);
    expect(find.text('Your plans'), findsOneWidget);
    expect(HiveService.getSessionById('draft')!.isCompleted, isTrue);
    expect(tester.takeException(), isNull);
  });

  workoutTest(
    'notification respects an editor discard prompt above the workout',
    (tester) async {
      await openShell(tester);
      await tester.tap(planRow());
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(WorkoutScreen));
      Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => PlanEditorScreen.edit(plan)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Unsaved name');
      await notify(tester, 1);
      expect(find.text('Discard changes?'), findsOneWidget);
      expect(allWorkouts(), findsOneWidget);
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsNothing);
      expect(find.text('Unsaved name'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(find.byType(PlanEditorScreen), findsNothing);
      expect(allWorkouts(), findsOneWidget);
    },
  );

  workoutTest(
    'old native snapshot finishes exact nonactive Week 1 without moving progress',
    (tester) async {
      await openShell(tester);
      final before = HiveService.progressForPlan(plan.splitId!, plan.id!)!;
      await tester.runAsync(() async {
        final repository = TrainingBlockRepository(ownerId: () => null);
        final block = await repository.createBlock(
          splitId: plan.splitId!,
          name: 'Strength',
          weekCount: 1,
        );
        final week = repository.weeksForBlock(plan.splitId!, block.id).single;
        session = session.copyWith(trainingWeekId: week.id, weekNumber: 1);
        await HiveService.putSessionRaw(session);
      });
      await tester.runAsync(
        () => HiveService.putPlanRaw(plan.copyWith(name: 'Renamed push')),
      );
      // notify deliberately supplies the pre-block native snapshot shape.
      await notify(tester, 1, stop: true);
      // The week bar says which block's Week 1 this is while the clock runs.
      expect(find.text('Strength'), findsOneWidget);
      expect(find.text('Week 1'), findsOneWidget);
      // Displayed the way Home shows plan names; the stored name is unchanged.
      expect(find.text('Renamed Push').first, findsOneWidget);
      expect(find.text('Log workout?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('finish-log')));
      await pumpUntil(
        tester,
        () => HiveService.getSessionById(session.id!)!.isCompleted,
      );
      await pumpWithStorage(tester);
      expect(HiveService.getSessionById(session.id!)!.isCompleted, isTrue);
      final after = HiveService.progressForPlan(plan.splitId!, plan.id!)!;
      expect(after.activeWeekId, before.activeWeekId);
      expect(after.revision, before.revision);
      expect(after.state, before.state);
    },
  );

  workoutTest('notification opens the exact session identity', (tester) async {
    final other = session.copyWith(id: 'other-draft', date: DateTime(2026, 2));
    await tester.runAsync(() => HiveService.putSessionRaw(other));
    await openShell(tester);
    await tester.tap(planRow());
    await tester.pumpAndSettle();
    await notify(tester, 1);
    // Same plan/week is not the same session: leave the other draft safely and
    // initialize the requested one rather than reusing the wrong workout.
    expect(allWorkouts(), findsOneWidget);
    expect(
      tester
          .widget<WorkoutScreen>(find.byType(WorkoutScreen))
          .destination
          ?.sessionId,
      'draft',
    );
  });
}

class _PendingSessions extends WorkoutSessionProvider {
  final Completer<void> pending = Completer<void>();

  @override
  Future<void> upsertSession(WorkoutSession session) => pending.future;
}
