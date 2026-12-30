import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/app_shell.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/update_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/history_screen.dart';
import 'package:gymapp/screens/home_screen.dart';
import 'package:gymapp/screens/stats_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/app_bottom_nav.dart';
import 'package:gymapp/widgets/history/history_journal_widgets.dart';
import 'package:gymapp/widgets/home/training_snapshot.dart';
import 'package:gymapp/widgets/statistics/training_overview.dart';
import 'package:gymapp/widgets/tab_gate.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';

/// Logging a set must cost the same however long the history is.
/// These count work (rows read, widgets rebuilt) rather than time.
void main() {
  final hiveHarness = HiveTestHarness();
  const history = 200;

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

  final plan = WorkoutPlan(
    id: 'push',
    name: 'Push Day',
    exercises: [ExerciseTemplate(name: 'Bench Press', sets: 3)],
  );

  WorkoutSession session(
    String id, {
    required DateTime date,
    bool completed = true,
    String lift = 'Bench Press',
    int sets = 3,
    DateTime? timerStartedAt,
  }) => WorkoutSession(
    id: id,
    planId: plan.id,
    planName: plan.name,
    date: date,
    isCompleted: completed,
    startedAt: completed ? null : date,
    timerStartedAt: timerStartedAt,
    durationSeconds: completed ? null : 60,
    exercises: [
      Exercise(
        name: lift,
        sets: [for (var i = 0; i < sets; i++) Set(reps: 8, weight: 60)],
      ),
    ],
  );

  Future<void> seedHistory() async {
    final today = DateUtils.dateOnly(DateTime.now());
    await Hive.box<WorkoutPlan>(HiveService.plansBox).put(plan.id, plan);
    await HiveService.putSessionsRaw({
      for (var i = 1; i <= history; i++)
        's$i': session('s$i', date: today.subtract(Duration(days: i))),
    });
  }

  Widget shellHost() => MultiProvider(
    providers: [
      ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
      ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
      ChangeNotifierProvider(create: (_) => SettingsProvider()),
      ChangeNotifierProvider(create: (_) => UpdateProvider()),
    ],
    child: MaterialApp(
      theme: buildTheme(const Color(0xFF00A2FF), Brightness.dark),
      home: const MediaQuery(
        data: MediaQueryData(size: Size(390, 800)),
        child: AppShell(),
      ),
    ),
  );

  // The widgets that do the work of each tab. Counting how often they
  // rebuild shows whether a tab did anything for a change.
  final tracked = <Type>{
    HomeScreen,
    HistoryScreen,
    StatsScreen,
    TrainingSnapshot,
    HistoryWorkoutRow,
    TrainingOverview,
    // What reruns when a selected value changes: the gate rebuilds, and its
    // builder only runs when the tab can be seen.
    TabGate,
  };
  late Map<Type, int> rebuilds;
  RebuildDirtyWidgetCallback? previousHook;
  setUp(() {
    rebuilds = {};
    previousHook = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      final type = element.widget.runtimeType;
      if (tracked.contains(type)) rebuilds[type] = (rebuilds[type] ?? 0) + 1;
    };
  });
  tearDown(() => debugOnRebuildDirtyWidget = previousHook);

  /// Writes through the provider, as the workout's autosave does.
  Future<void> write(
    WidgetTester tester,
    WorkoutSessionProvider provider,
    WorkoutSession session,
  ) async {
    await tester.runAsync(() => provider.upsertSession(session));
    await tester.pump();
  }

  WorkoutSessionProvider providerOf(WidgetTester tester) =>
      tester.element(find.byType(AppShell)).read<WorkoutSessionProvider>();

  Future<void> openTab(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(
        of: find.byType(AppBottomNav),
        matching: find.text(label),
      ),
    );
    await tester.pumpAndSettle();
  }

  int snapshotSessions(WidgetTester tester) =>
      tester
          .widget<TrainingSnapshot>(
            find.byType(TrainingSnapshot, skipOffstage: false),
          )
          .sessions
          .length;

  int overviewSessions(WidgetTester tester) =>
      tester
          .widget<TrainingOverview>(
            find.byType(TrainingOverview, skipOffstage: false),
          )
          .sessions
          .length;

  testWidgets('logging sets in a long history rebuilds no tab and scans '
      'nothing', (tester) async {
    await tester.runAsync(seedHistory);
    await tester.pumpWidget(shellHost());
    await tester.pumpAndSettle();
    final provider = providerOf(tester);
    expect(provider.sessions, hasLength(history));
    expect(find.byType(TrainingSnapshot), findsOneWidget);

    // The workout starts: its timer runs, so it becomes the live workout.
    // That is a change Home can show, once.
    final today = DateTime.now();
    final workout = session(
      'now',
      date: today,
      completed: false,
      timerStartedAt: today,
      sets: 1,
    );
    await write(tester, provider, workout);
    await tester.pumpAndSettle();

    final scans = HiveService.sessionScans;
    final reloads = provider.fullReloads;
    final list = provider.sessions;
    rebuilds.clear();

    // Ten sets, each an autosave.
    for (var sets = 2; sets <= 11; sets++) {
      await write(
        tester,
        provider,
        session(
          'now',
          date: today,
          completed: false,
          timerStartedAt: today,
          sets: sets,
        ),
      );
    }
    await tester.pumpAndSettle();

    expect(
      HiveService.sessionScans,
      scans,
      reason: 'a set must not read or sort the history',
    );
    expect(provider.fullReloads, reloads);
    expect(identical(provider.sessions, list), isTrue);
    expect(rebuilds, isEmpty, reason: 'no tab has anything new to show');
  });

  testWidgets('tabs behind a pushed workout hold still, and catch up when '
      'seen', (tester) async {
    await tester.runAsync(seedHistory);
    await tester.pumpWidget(shellHost());
    await tester.pumpAndSettle();
    // Each tab is built when it is first opened, and stays.
    for (final tab in ['History', 'Stats', 'Home']) {
      await openTab(tester, tab);
    }
    final provider = providerOf(tester);
    final shell = tester.element(find.byType(AppShell));
    expect(snapshotSessions(tester), history);
    expect(overviewSessions(tester), history);
    expect(
      find.text('Zottman Curl', skipOffstage: false),
      findsNothing,
      reason: 'no workout with that lift exists yet',
    );

    // The workout screen covers the shell; the user finishes a workout there.
    final covering = MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('Workout')),
    );
    Navigator.of(shell).push(covering);
    await tester.pumpAndSettle();
    rebuilds.clear();
    final scans = HiveService.sessionScans;

    await write(
      tester,
      provider,
      session('finished', date: DateTime.now(), lift: 'Zottman Curl'),
    );
    await tester.pumpAndSettle();

    expect(provider.sessions.first.id, 'finished');
    expect(HiveService.sessionScans, scans);
    expect(
      rebuilds.keys.toSet().intersection({
        TrainingSnapshot,
        HistoryWorkoutRow,
        TrainingOverview,
      }),
      isEmpty,
      reason: 'a covered shell does no work for a change it cannot show',
    );
    // Home's summary is still the old one, behind the workout.
    expect(snapshotSessions(tester), history);

    // Back to the shell: Home shows the new workout at once.
    Navigator.of(shell).pop();
    await tester.pumpAndSettle();
    expect(snapshotSessions(tester), history + 1);

    // History and Stats did nothing while offstage, then show it when opened.
    expect(find.text('Zottman Curl', skipOffstage: false), findsNothing);
    expect(overviewSessions(tester), history);
    await openTab(tester, 'History');
    expect(find.text('Push Day'), findsWidgets);
    expect(find.byKey(const ValueKey('history-row-finished')), findsOneWidget);
    expect(overviewSessions(tester), history);

    await openTab(tester, 'Stats');
    expect(overviewSessions(tester), history + 1);
  });
}
