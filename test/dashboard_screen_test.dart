import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/split.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/dashboard_screen.dart';
import 'package:gymapp/screens/history_screen.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/sample_data_seeder.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/dashboard/stat_tile.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

void main() {
  final harness = HiveTestHarness();
  late List<WorkoutPlan> samplePlans;
  late List<WorkoutSession> sampleSessions;

  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
    await harness.open(includeSplits: true);
    await HiveService.putSplitRaw(
      gym.Split(id: 'main', name: 'Main', createdAt: DateTime(2026)),
    );
    await SampleDataSeeder.seedSampleData(splitId: 'main');
    samplePlans = HiveService.getPlans(splitId: 'main');
    sampleSessions = HiveService.getSessions(splitId: 'main');
  });
  setUp(() async {
    await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
    await Hive.box<gym.Split>(HiveService.splitsBox).clear();
    await HiveService.clearTrainingData();
  });
  tearDownAll(harness.close);

  Future<void> pumpDashboard(
    WidgetTester tester, {
    required List<WorkoutPlan> plans,
    required List<WorkoutSession> sessions,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<WorkoutPlanProvider>(
            create: (_) => _Plans(plans),
          ),
          ChangeNotifierProvider<WorkoutSessionProvider>(
            create: (_) => _Sessions(sessions),
          ),
          ChangeNotifierProvider<SettingsProvider>(
            create: (_) => SettingsProvider(),
          ),
        ],
        child: MaterialApp(
          theme: buildTheme(const Color(0xFF00A2FF), Brightness.light),
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!,
              ),
          home: const DashboardScreen(),
        ),
      ),
    );
    await pumpWithStorage(tester);
  }

  testWidgets('a full dashboard does not overflow at large text', (
    tester,
  ) async {
    expect(sampleSessions, isNotEmpty);
    await pumpDashboard(
      tester,
      plans: samplePlans,
      sessions: sampleSessions,
      textScale: 2,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('counts the records that Stats and History count', (
    tester,
  ) async {
    final records = const StatisticsAnalyticsService().recordEvents(
      sampleSessions,
    );
    expect(records, isNotEmpty);
    await pumpDashboard(tester, plans: samplePlans, sessions: sampleSessions);
    expect(
      tester.widget<StatTile>(find.widgetWithText(StatTile, 'Records')).value,
      '${records.length}',
    );
  });

  for (final planDeleted in [false, true]) {
    testWidgets('Resume opens the draft on show, not another for the same week '
        '(${planDeleted ? 'plan deleted' : 'plan kept'})', (tester) async {
      WorkoutSession draft(String id, int day, String exercise) =>
          WorkoutSession(
            id: id,
            planId: 'plan-1',
            planName: 'Push day',
            weekNumber: 7,
            date: DateTime(2026, 10, day),
            isCompleted: false,
            exercises: [
              Exercise(name: exercise, sets: [gym.Set(weight: 80, reps: 8)]),
            ],
          );
      final selected = draft('selected', 1, 'Selected exercise');
      final plans = [
        if (!planDeleted)
          WorkoutPlan(
            id: 'plan-1',
            name: 'Push day',
            exercises: [ExerciseTemplate(name: 'Bench press', sets: 1)],
          ),
      ];
      await tester.runAsync(() async {
        final box = Hive.box<WorkoutSession>(HiveService.sessionsBox);
        await box.put(selected.id, selected);
        await box.put('competing', draft('competing', 2, 'Wrong exercise'));
        await harness.prepareTraining(plans);
      });
      await pumpDashboard(tester, plans: plans, sessions: [selected]);

      await tester.tap(find.text('Resume'));
      await pumpWithStorage(tester);
      expect(find.text('Selected exercise'), findsOneWidget);
      expect(find.text('Wrong exercise'), findsNothing);
      if (planDeleted) {
        expect(find.byType(EditSessionScreen), findsOneWidget);
      } else {
        final workout = tester.widget<WorkoutScreen>(
          find.byType(WorkoutScreen),
        );
        expect(workout.destination?.sessionId, 'selected');
      }
    });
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

  final List<WorkoutSession> values;

  @override
  List<WorkoutSession> get sessions => values;
}
