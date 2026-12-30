import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/live_record_tracker.dart';

import 'support/hive_test_harness.dart';

/// The live PR marks the workout screen shows while sets are entered.
void main() {
  const bench = 'builtin:bench-press';
  final harness = HiveTestHarness();

  setUp(() => harness.open());
  tearDown(() => harness.close());

  WorkoutSession workout(
    String? id,
    int day,
    List<Set> sets, {
    bool completed = true,
    String splitId = 'split',
  }) => WorkoutSession(
    id: id,
    splitId: splitId,
    planId: 'plan',
    planName: 'Push',
    date: DateTime(2026, 3, day),
    isCompleted: completed,
    exercises: [Exercise(name: 'Bench Press', exerciseId: bench, sets: sets)],
  );

  Future<void> logged(WorkoutSession session) =>
      HiveService.putSessionRaw(session);

  test('marks only sets heavier than earlier logs in the split', () async {
    await logged(workout('w1', 1, [Set(weight: 100, reps: 5)]));
    // Another split's heavier log does not count.
    await logged(
      workout('other', 2, [Set(weight: 200, reps: 5)], splitId: 'elsewhere'),
    );
    final tracker = LiveRecordTracker(splitId: () => 'split');
    final draft = workout('d', 10, [
      Set(weight: 90, reps: 5),
      Set(weight: 110, reps: 5),
    ], completed: false);

    expect(tracker.marksFor(draft), {
      0: {1},
    });
  });

  test('an edited log is judged only against logs before it', () async {
    await logged(workout('w1', 1, [Set(weight: 100, reps: 5)]));
    final edited = workout('w2', 5, [Set(weight: 120, reps: 5)]);
    await logged(edited);
    await logged(workout('w3', 9, [Set(weight: 150, reps: 5)]));
    final tracker = LiveRecordTracker(splitId: () => 'split');

    expect(tracker.marksFor(edited), {
      0: {0},
    });
  });
}
