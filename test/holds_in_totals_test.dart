import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/utils/plan_stats.dart';

import 'support/hive_test_harness.dart';

/// A hold stores its seconds where other lifts store reps, so every total has
/// to leave them out, and plans and Stats have to use the same totals.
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

  test('a plan adds up the same volume as Stats', () {
    final plan = WorkoutPlan(id: 'p', name: 'Core', exercises: []);
    expect(service.sessionStatistics(mixed).volumeLoad, 900);
    expect(PlanStat.compute([plan], [mixed]).single.volumeKg, 900);
  });
}
