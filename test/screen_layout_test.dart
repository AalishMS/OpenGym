import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/split.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/providers/training_block_provider.dart';
import 'package:gymapp/providers/update_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/dashboard_screen.dart';
import 'package:gymapp/screens/history_screen.dart';
import 'package:gymapp/screens/settings_screen.dart';
import 'package:gymapp/screens/stats_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/theme/app_theme.dart';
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
    // What fits depends on the production glyphs, not test squares.
    await loadBundledFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
    );
    await hiveHarness.open(includeSplits: true);
    await HiveService.putSplitRaw(
      gym.Split(
        id: 'current',
        name: 'Current split',
        createdAt: DateTime(2026),
      ),
    );
  });

  tearDownAll(() async {
    await hiveHarness.close();
  });

  Widget host(
    Widget screen, {
    Size size = const Size(390, 800),
    double textScale = 1,
    List<WorkoutPlan> plans = const [],
    List<WorkoutSession> sessions = const [],
    WorkoutSessionProvider? sessionProvider,
    SettingsProvider? settingsProvider,
    TrainingBlockProvider? trainingProvider,
  }) {
    return MultiProvider(
      providers: [
        if (trainingProvider != null)
          ChangeNotifierProvider<TrainingBlockProvider>.value(
            value: trainingProvider,
          ),
        if (screen is SettingsScreen)
          ChangeNotifierProvider<SplitProvider>(
            create: (_) => SplitProvider(userIdProvider: () => null),
          ),
        ChangeNotifierProvider<WorkoutPlanProvider>(
          create: (_) => _Plans(plans),
        ),
        ChangeNotifierProvider<WorkoutSessionProvider>(
          create: (_) => sessionProvider ?? _Sessions(sessions),
        ),
        ChangeNotifierProvider<SettingsProvider>.value(
          value: settingsProvider ?? SettingsProvider(),
        ),
        ChangeNotifierProvider<UpdateProvider>.value(value: _Updates()),
      ],
      child: MaterialApp(
        theme: buildTheme(const Color(0xFF00A2FF), Brightness.dark),
        home: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
          ),
          child: SizedBox(
            width: size.width,
            height: size.height,
            child: screen,
          ),
        ),
      ),
    );
  }

  Future<void> seedPopulatedData() async {
    const exerciseName = 'Bench Press';
    final now = DateTime(2026, 8, 28);
    final plan = WorkoutPlan(
      id: 'plan-1',
      name: 'Push Day',
      exercises: [ExerciseTemplate(name: exerciseName, sets: 3)],
    );
    final sessions = [
      WorkoutSession(
        id: 'session-1',
        planName: 'Push Day',
        date: now,
        exercises: [
          Exercise(
            name: exerciseName,
            sets: [Set(reps: 5, weight: 80), Set(reps: 5, weight: 82.5)],
          ),
        ],
      ),
      WorkoutSession(
        id: 'session-2',
        planName: 'Push Day',
        date: now.subtract(const Duration(days: 7)),
        exercises: [
          Exercise(name: exerciseName, sets: [Set(reps: 5, weight: 75)]),
        ],
      ),
    ];
    await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
    await Hive.box<WorkoutPlan>(HiveService.plansBox).add(plan);
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).addAll(sessions);
  }

  List<WorkoutPlan> storedPlans() =>
      Hive.box<WorkoutPlan>(HiveService.plansBox).values.toList();
  List<WorkoutSession> storedSessions() =>
      Hive.box<WorkoutSession>(HiveService.sessionsBox).values.toList();

  testWidgets('every main screen fits a small phone at large text', (
    tester,
  ) async {
    await tester.runAsync(seedPopulatedData);
    for (final screen in const [
      HistoryScreen(),
      StatsScreen(),
      DashboardScreen(),
      SettingsScreen(),
    ]) {
      await tester.pumpWidget(
        host(
          screen,
          size: const Size(320, 700),
          textScale: 2,
          plans: storedPlans(),
          sessions: storedSessions(),
        ),
      );
      await tester.pump();
      expect(find.byWidget(screen), findsOneWidget);
      expect(tester.takeException(), isNull, reason: '$screen');
    }
  });

  testWidgets('statistics refreshes when sessions provider changes', (
    tester,
  ) async {
    final session = WorkoutSession(
      id: 'session-1',
      planName: 'Push Day',
      date: DateTime.now(),
      exercises: [
        Exercise(name: 'Bench Press', sets: [Set(reps: 5, weight: 80)]),
      ],
    );
    final sessions = _Sessions([session]);

    await tester.pumpWidget(
      host(const StatsScreen(), sessionProvider: sessions),
    );
    await tester.pump();
    expect(find.text('400 kg'), findsWidgets);

    sessions.replace([...sessions.values, session.copyWith(id: 'session-2')]);
    await tester.pump();

    expect(find.text('800 kg'), findsWidgets);
  });

  testWidgets('the weight unit switches between kg and lbs and is stored', (
    tester,
  ) async {
    // The page is laid out 4000 tall; make the view match so taps land.
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 4000);
    addTearDown(tester.view.reset);
    final settings = SettingsProvider();
    await tester.pumpWidget(
      host(
        const SettingsScreen(),
        size: const Size(390, 4000),
        settingsProvider: settings,
      ),
    );
    await tester.pumpAndSettle();
    expect(settings.weightUnit, 'kg');

    await tester.tap(find.text('Pounds'));
    await tester.pumpAndSettle();
    expect(settings.weightUnit, 'lbs');
    expect(
      (await SharedPreferences.getInstance()).getString('weight_unit'),
      'lbs',
    );

    await tester.tap(find.text('Kilograms'));
    await tester.pumpAndSettle();
    expect(settings.weightUnit, 'kg');
  });

  testWidgets(
    'loading sample data and clearing a split ask first, then refresh blocks',
    (tester) async {
      var clearCalls = 0;
      var sampleCalls = 0;
      final settings = SettingsProvider();
      final training = _CountingTraining();
      addTearDown(training.dispose);
      await tester.pumpWidget(
        host(
          SettingsScreen(
            onClearData: (splitId) async {
              expect(splitId, 'current');
              clearCalls++;
            },
            onLoadSampleData: () async => sampleCalls++,
          ),
          size: const Size(390, 4000),
          settingsProvider: settings,
          trainingProvider: training,
        ),
      );
      await tester.pump();
      final reloadsBefore = training.reloads;
      await tester.ensureVisible(find.text('Load sample data'));
      await tester.tap(find.text('Load sample data'));
      await tester.pump();
      await tester.tap(find.text('Load'));
      await tester.pumpAndSettle();
      // Stats reads blocks from this provider, so new sample blocks must show
      // without an app restart.
      expect(training.reloads, reloadsBefore + 1);
      await tester.ensureVisible(find.text('Clear current split data'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear current split data'));
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.text('Clear split data'),
        ),
      );
      await tester.pumpAndSettle();
      expect(sampleCalls, 1);
      expect(clearCalls, 1);
      expect(training.reloads, reloadsBefore + 2);
    },
  );

  testWidgets('clearing settings data preserves the other split', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
      await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
      await HiveService.putSplitRaw(
        gym.Split(
          id: 'other',
          name: 'Other split',
          createdAt: DateTime(2026, 2),
        ),
      );
      for (final splitId in ['current', 'other']) {
        await HiveService.putPlanRaw(
          WorkoutPlan(
            id: '$splitId-plan',
            splitId: splitId,
            name: 'Push',
            exercises: [],
          ),
        );
        await HiveService.putSessionRaw(
          WorkoutSession(
            id: '$splitId-session',
            splitId: splitId,
            planName: 'Push',
            date: DateTime(2026),
            exercises: [],
          ),
        );
      }
    });
    await tester.runAsync(
      () => TrainingBlockMigration().normalize(ownerId: null),
    );
    final otherPlan = HiveService.getPlanById('other-plan')!.toJson();
    final otherSession = HiveService.getSessionById('other-session')!.toJson();
    await tester.pumpWidget(
      host(const SettingsScreen(), size: const Size(390, 4000)),
    );
    await tester.pump();
    await tester.ensureVisible(find.text('Clear current split data'));
    await tester.tap(find.text('Clear current split data'));
    await tester.pump();
    expect(find.textContaining('in "Current split"'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(HiveService.getPlans(splitId: 'current'), hasLength(1));

    await tester.tap(find.text('Clear current split data'));
    await tester.pump();
    await tester.runAsync(() => tester.tap(find.text('Clear split data')));
    await pumpUntil(
      tester,
      () => HiveService.getSessionById('current-session')!.deletedAt != null,
    );
    await pumpWithStorage(tester);

    expect(HiveService.getPlans(splitId: 'current'), isEmpty);
    expect(HiveService.getSessions(splitId: 'current'), isEmpty);
    expect(HiveService.getPlanById('current-plan')!.dirty, isTrue);
    expect(HiveService.getSessionById('current-session')!.dirty, isTrue);
    expect(HiveService.getPlanById('other-plan')!.toJson(), otherPlan);
    expect(HiveService.getSessionById('other-session')!.toJson(), otherSession);
    expect(HiveService.getSplits(), hasLength(2));
    expect(find.text('Data cleared for "Current split"'), findsOneWidget);
  });
}

class _CountingTraining extends TrainingBlockProvider {
  int reloads = 0;

  _CountingTraining()
    : super(splitIdProvider: () => 'current', ownerId: () => null);

  @override
  void reload() {
    reloads++;
    super.reload();
  }
}

class _Plans extends WorkoutPlanProvider {
  _Plans(this.values);

  final List<WorkoutPlan> values;

  @override
  List<WorkoutPlan> get plans => values;
}

class _Sessions extends WorkoutSessionProvider {
  _Sessions(this.values);

  List<WorkoutSession> values;

  @override
  List<WorkoutSession> get sessions => values;

  /// The provider hands out a new list when its contents change; readers
  /// compare it by identity.
  void replace(List<WorkoutSession> next) {
    values = next;
    notifyListeners();
  }
}

class _Updates extends UpdateProvider {
  @override
  Future<void> loadInstalledVersion() async {}
}
