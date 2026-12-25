import 'package:flutter/material.dart' hide Split;
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/utils/plan_stats.dart';
import 'package:gymapp/widgets/dashboard/last_session_tile.dart';
import 'package:gymapp/widgets/statistics/strength_trend.dart';
import 'package:gymapp/widgets/statistics/training_overview.dart';

import 'support/hive_test_harness.dart';

/// A hold stores its seconds where other lifts store reps, so every total has
/// to leave them out, and every screen has to use the same totals.
void main() {
  final harness = HiveTestHarness();
  setUpAll(harness.open);
  tearDownAll(harness.close);

  const service = StatisticsAnalyticsService();
  final now = DateTime.now();

  Exercise lift(String name, String id, double kg, int reps) => Exercise(
    name: name,
    exerciseId: id,
    sets: [for (var i = 0; i < 3; i++) gym.Set(weight: kg, reps: reps)],
  );

  WorkoutSession workout(String id, List<Exercise> exercises, {int ago = 0}) =>
      WorkoutSession(
        id: id,
        planId: 'p',
        planName: 'Core',
        date: DateTime(now.year, now.month, now.day - ago),
        exercises: exercises,
      );

  final mixed = workout('w', [
    lift('Bench Press', 'builtin:bench-press', 60, 5),
    lift('Plank', 'builtin:plank', 10, 60),
  ]);

  Future<void> show(WidgetTester tester, Widget child) => tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(const Color(0xFF41B9B9), Brightness.dark),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );

  String shown(WidgetTester tester) => [
    for (final text in tester.widgetList<RichText>(find.byType(RichText)))
      text.text.toPlainText(),
  ].join(' | ');

  test('a plan adds up the same volume as Stats', () {
    final plan = WorkoutPlan(id: 'p', name: 'Core', exercises: []);
    expect(service.sessionStatistics(mixed).volumeLoad, 900);
    expect(PlanStat.compute([plan], [mixed]).single.volumeKg, 900);
  });

  testWidgets('the last workout shows the volume Stats does', (tester) async {
    await show(tester, LastSessionTile(session: mixed));
    expect(shown(tester), contains('900 kg volume'));
    expect(shown(tester), contains('6 sets'));
  });

  testWidgets('the weekly overview counts reps, not seconds', (tester) async {
    await show(
      tester,
      TrainingOverview(
        sessions: [mixed],
        weeks: service.weeklyVolume([mixed]),
        showCurrentWeek: true,
        exercise: null,
        weightUnit: 'kg',
        onChooseExercise: () {},
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('15'), findsOneWidget);
    expect(find.text('195'), findsNothing);
    expect(find.text('6'), findsWidgets);
  });

  testWidgets('assistance that did not change reads as the same', (
    tester,
  ) async {
    Future<void> trend(double first, double last) => show(
      tester,
      StrengthTrend(
        key: UniqueKey(),
        progress: service.exerciseProgress(
          [
            workout('a', [
              lift('Pull-ups', 'builtin:pull-ups', first, 5),
            ], ago: 7),
            workout('b', [lift('Pull-ups', 'builtin:pull-ups', last, 5)]),
          ],
          'Pull-ups',
          ExerciseMetric.bestWeight,
        ),
        metric: ExerciseMetric.bestWeight,
        weightUnit: 'kg',
      ),
    );
    await trend(-20, -20);
    expect(find.text('Same'), findsOneWidget);
    expect(shown(tester), isNot(contains('Bodyweight')));
    await trend(-20, -15);
    expect(find.text('Same'), findsNothing);
  });
}
