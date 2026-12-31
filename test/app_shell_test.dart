import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/app_shell.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/split.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/navigation/workout_destination.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/update_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/history_screen.dart';
import 'package:gymapp/screens/settings_screen.dart';
import 'package:gymapp/screens/stats_screen.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/theme/breakpoints.dart';
import 'package:gymapp/widgets/app_bottom_nav.dart';
import 'package:gymapp/widgets/app_nav_rail.dart';
import 'package:gymapp/widgets/home/training_snapshot.dart';
import 'package:gymapp/widgets/home/up_next_card.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';

void main() {
  final hiveHarness = HiveTestHarness();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
    );
    await hiveHarness.open();
  });

  tearDownAll(() async {
    await hiveHarness.close();
  });

  setUp(() async {
    // AppShell restores the native timer after its first frame. Mock the
    // channel in every test, including when runAsync lets that work complete.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(
            'com.aalishms.opengym/workout_timer_notification',
          ),
          (_) async => null,
        );
    await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
  });

  Future<void> seedHomeTraining({bool withLastWeek = false}) async {
    final plan = WorkoutPlan(
      id: 'shell-plan',
      name: 'Push Day',
      exercises: [ExerciseTemplate(name: 'Bench Press', sets: 1)],
    );
    final session = WorkoutSession(
      id: 'shell-session',
      planId: plan.id,
      planName: plan.name,
      date: DateTime.now(),
      exercises: [
        Exercise(name: 'Bench Press', sets: [Set(reps: 8, weight: 50)]),
      ],
    );
    await Hive.box<WorkoutPlan>(HiveService.plansBox).put(plan.id, plan);
    await Hive.box<WorkoutSession>(
      HiveService.sessionsBox,
    ).put(session.id, session);
    if (!withLastWeek) return;
    final earlier = WorkoutSession(
      id: 'shell-session-last-week',
      planId: plan.id,
      planName: plan.name,
      date: DateTime.now().subtract(const Duration(days: 7)),
      exercises: [
        Exercise(name: 'Bench Press', sets: [Set(reps: 8, weight: 40)]),
      ],
    );
    await Hive.box<WorkoutSession>(
      HiveService.sessionsBox,
    ).put(earlier.id, earlier);
  }

  Widget shellHost(double width, {double textScale = 1}) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
        ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
        ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ChangeNotifierProvider(create: (_) => UpdateProvider()),
      ],
      child: MaterialApp(
        theme: buildTheme(const Color(0xFF00A2FF), Brightness.dark),
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 800),
            textScaler: TextScaler.linear(textScale),
          ),
          child: const AppShell(),
        ),
      ),
    );
  }

  Widget bottomNavHost({double textScale = 1}) {
    return MaterialApp(
      theme: buildTheme(const Color(0xFF00A2FF), Brightness.dark),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(
          bottomNavigationBar: AppBottomNav(currentIndex: 0, onTap: (_) {}),
        ),
      ),
    );
  }

  testWidgets('each tab opens its screen and system Back returns to Home', (
    tester,
  ) async {
    await tester.runAsync(seedHomeTraining);
    await tester.pumpWidget(shellHost(390));
    await tester.pumpAndSettle();
    expect(find.byType(AppNavRail), findsNothing);
    for (final (label, screen) in [
      ('History', HistoryScreen),
      ('Stats', StatsScreen),
      ('Settings', SettingsScreen),
    ]) {
      await tester.tap(find.text('Manage'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AppBottomNav),
          matching: find.text(label),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(screen), findsOneWidget, reason: label);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        tester.widget<AppBottomNav>(find.byType(AppBottomNav)).currentIndex,
        0,
      );
      // Leaving Home also leaves Manage.
      expect(find.text('Manage'), findsOneWidget);
      expect(find.text('Start workout'), findsOneWidget);
    }
  });

  testWidgets('the weekly summary opens Stats on the week in progress', (
    tester,
  ) async {
    await tester.runAsync(() => seedHomeTraining(withLastWeek: true));
    await tester.pumpWidget(shellHost(390));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('weekly-training-link')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<AppBottomNav>(find.byType(AppBottomNav)).currentIndex,
      2,
    );
    expect(find.textContaining('This week  /'), findsOneWidget);
  });

  testWidgets('swipes move through the Stats sections before the next tab', (
    tester,
  ) async {
    await tester.runAsync(seedHomeTraining);
    await tester.pumpWidget(shellHost(390));
    await tester.pumpAndSettle();
    int selectedTab() =>
        tester.widget<AppBottomNav>(find.byType(AppBottomNav)).currentIndex;
    Future<void> swipe(double dx) async {
      // The header is outside the charts that own horizontal browsing.
      final start = Offset(tester.getCenter(find.byType(AppShell)).dx, 30);
      await tester.dragFrom(start, Offset(dx, 0));
      await tester.pumpAndSettle();
    }

    await swipe(-250);
    expect(selectedTab(), 1);
    for (final section in ['Overview', 'Strength', 'Blocks', 'Records']) {
      await swipe(-250);
      expect(selectedTab(), 2);
      final semantics = tester.widget<Semantics>(
        find
            .ancestor(
              of: find.byKey(ValueKey('statistics-tab-$section')),
              matching: find.byType(Semantics),
            )
            .first,
      );
      expect(semantics.properties.selected, isTrue, reason: section);
    }
    await swipe(-250);
    expect(selectedTab(), 3);
  });

  group('workout in progress strip', () {
    Future<void> seedLive({
      required bool running,
      Duration startedAgo = const Duration(minutes: 20),
    }) async {
      final now = DateTime.now();
      final session = WorkoutSession(
        id: 'live-session',
        planName: 'Leg Day',
        date: now.subtract(startedAgo),
        startedAt: now.subtract(startedAgo),
        isCompleted: false,
        timerStartedAt:
            running ? now.subtract(const Duration(minutes: 5)) : null,
        durationSeconds: 600,
        exercises: [
          Exercise(name: 'Squat', sets: [Set(reps: 5, weight: 100)]),
        ],
      );
      await Hive.box<WorkoutSession>(
        HiveService.sessionsBox,
      ).put(session.id, session);
    }

    final strip = find.byKey(const ValueKey('active-workout-bar'));

    testWidgets('shows a running workout with a ticking clock', (tester) async {
      await tester.runAsync(() => seedLive(running: true));
      await tester.pumpWidget(shellHost(390));
      await tester.pump();

      expect(strip, findsOneWidget);
      expect(find.text('Leg Day'), findsOneWidget);
      expect(find.text('Workout in progress'), findsOneWidget);
      String clock() =>
          tester
              .widget<Text>(find.textContaining(RegExp(r'^1[5-9]:\d\d$')))
              .data!;
      final before = clock();
      // The clock reads wall time, so wait for the next second to show.
      await pumpUntil(tester, () => clock() != before);
    });

    testWidgets('a recent paused workout shows as paused', (tester) async {
      await tester.runAsync(() => seedLive(running: false));
      await tester.pumpWidget(shellHost(390));
      await tester.pump();

      expect(find.text('Workout paused'), findsOneWidget);
      expect(find.text('10:00'), findsOneWidget);
    });

    testWidgets('a paused workout left for days is not shown', (tester) async {
      await tester.runAsync(
        () => seedLive(running: false, startedAgo: const Duration(days: 3)),
      );
      await tester.pumpWidget(shellHost(390));
      await tester.pump();

      expect(strip, findsNothing);
    });

    testWidgets('disappears once the workout is finished', (tester) async {
      await tester.runAsync(() => seedLive(running: true));
      await tester.pumpWidget(shellHost(390));
      await tester.pump();
      expect(strip, findsOneWidget);

      await tester.runAsync(() async {
        final box = Hive.box<WorkoutSession>(HiveService.sessionsBox);
        await box.put(
          'live-session',
          box
              .get('live-session')!
              .copyWith(isCompleted: true, timerStartedAt: null),
        );
      });
      await tester.pumpAndSettle();
      expect(strip, findsNothing);
    });

    testWidgets('Home offers to resume the plan that is in progress', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await seedHomeTraining();
        await seedLive(running: true);
        final box = Hive.box<WorkoutSession>(HiveService.sessionsBox);
        await box.put(
          'live-session',
          box
              .get('live-session')!
              .copyWith(planId: 'shell-plan', planName: 'Push Day'),
        );
      });
      await tester.pumpWidget(shellHost(390));
      await tester.pump();

      // The card offers to resume it, with its clock, so the strip has
      // nothing to add on Home. The other tabs still get it.
      expect(
        find.descendant(
          of: find.byType(UpNextCard),
          matching: find.text('In progress'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(UpNextCard),
          matching: find.byKey(const ValueKey('workout_elapsed_time')),
        ),
        findsOneWidget,
      );
      expect(find.text('Resume workout'), findsOneWidget);
      expect(find.text('Next up'), findsNothing);
      expect(strip, findsNothing);

      await tester.tap(find.text('Stats'));
      await tester.pump();
      expect(strip, findsOneWidget);
      await tester.tap(find.text('Home'));
      await tester.pump();
      expect(strip, findsNothing);

      await tester.runAsync(() async {
        final box = Hive.box<WorkoutSession>(HiveService.sessionsBox);
        await box.put(
          'live-session',
          box
              .get('live-session')!
              .copyWith(isCompleted: true, timerStartedAt: null),
        );
      });
      await tester.pump();
      expect(find.text('Next up'), findsOneWidget);
      expect(find.text('Start workout'), findsOneWidget);
    });
  });

  testWidgets('a trained weekday opens its latest workout and returns Home', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await seedHomeTraining();
      // Give the plan a split, block and week to log in.
      await hiveHarness.prepareTraining([]);
    });
    addTearDown(
      () => tester.runAsync(() async {
        await HiveService.clearTrainingData();
        await Hive.box<gym.Split>(HiveService.splitsBox).clear();
      }),
    );
    await tester.pumpWidget(shellHost(390));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(
      find.descendant(
        of: find.byType(TrainingSnapshot),
        matching: find.byKey(
          ValueKey('training-day-${DateTime.now().weekday - 1}'),
        ),
      ),
    );
    await pumpWithStorage(tester);
    // The workout it was logged in, at that log.
    expect(
      tester.widget<WorkoutScreen>(find.byType(WorkoutScreen)).destination,
      isA<WorkoutDestination>().having(
        (destination) => destination.sessionId,
        'sessionId',
        'shell-session',
      ),
    );
    expect(find.text('Bench Press'), findsWidgets);

    await tester.tap(find.byTooltip('Back'));
    await pumpWithStorage(tester);
    expect(find.byType(WorkoutScreen), findsNothing);
    expect(find.byType(HistoryScreen), findsNothing);
    expect(find.byType(TrainingSnapshot), findsOneWidget);
    expect(
      tester.widget<AppBottomNav>(find.byType(AppBottomNav)).currentIndex,
      0,
    );
  });

  testWidgets('a wide window gets the navigation rail and the dashboard', (
    tester,
  ) async {
    await tester.pumpWidget(shellHost(Breakpoints.medium));
    await tester.pumpAndSettle();

    expect(find.byType(AppNavRail), findsOneWidget);
    expect(find.byType(AppBottomNav), findsNothing);
    expect(
      find.descendant(
        of: find.byType(AppNavRail),
        matching: find.text('Dashboard'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('the active destination is announced as selected', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(bottomNavHost());
    final plansSemantics = tester.getSemantics(find.text('Home'));
    expect(plansSemantics.label, contains('Home'));
    expect(
      plansSemantics.getSemanticsData().flagsCollection.isSelected,
      Tristate.isTrue,
    );
    expect(
      plansSemantics.getSemanticsData().hasAction(SemanticsAction.tap),
      isTrue,
    );

    await tester.pumpWidget(shellHost(Breakpoints.medium));
    await tester.pumpAndSettle();
    final dashboardDestination = find.descendant(
      of: find.byType(AppNavRail),
      matching: find.text('Dashboard'),
    );
    final dashboardSemantics = tester.getSemantics(dashboardDestination);
    expect(dashboardSemantics.label, contains('Dashboard'));
    expect(
      dashboardSemantics.getSemanticsData().flagsCollection.isSelected,
      Tristate.isTrue,
    );
    expect(
      dashboardSemantics.getSemanticsData().hasAction(SemanticsAction.tap),
      isTrue,
    );

    semantics.dispose();
  });

  testWidgets('compact navigation does not overflow at 2x text scale', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 600);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(bottomNavHost(textScale: 2));
    await tester.pump();

    expect(tester.view.physicalSize.width, 320);
    expect(tester.takeException(), isNull);
  });
}
