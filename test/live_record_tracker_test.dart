import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/live_record_tracker.dart';

import 'support/hive_test_harness.dart';

/// The record marks the workout screen shows while sets are entered.
void main() {
  const bench = 'builtin:bench-press';
  final harness = HiveTestHarness();

  setUp(() => harness.open());
  tearDown(() => harness.close());

  WorkoutSession workout(
    String? id,
    int day,
    List<Set> sets, {
    List<Set>? plank,
    bool completed = true,
    String splitId = 'split',
  }) => WorkoutSession(
    id: id,
    splitId: splitId,
    planId: 'plan',
    planName: 'Push',
    date: DateTime(2026, 3, day),
    isCompleted: completed,
    exercises: [
      Exercise(name: 'Bench Press', exerciseId: bench, sets: sets),
      if (plank != null)
        Exercise(name: 'Plank', exerciseId: 'builtin:plank', sets: plank),
    ],
  );

  Future<void> logged(WorkoutSession session) =>
      HiveService.putSessionRaw(session);

  test('marks only sets that beat earlier logs in the split', () async {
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

  test('one set per lift, whatever best it beat', () async {
    await logged(
      workout(
        'w1',
        1,
        [Set(weight: 100, reps: 5)],
        plank: [Set(weight: 0, reps: 45)],
      ),
    );
    final tracker = LiveRecordTracker(splitId: () => 'split');
    Object marks(List<Set> sets, {List<Set>? plank}) => tracker.marksFor(
      workout('d', 10, sets, plank: plank, completed: false),
    );

    // One more rep at the same weight, and a longer hold.
    expect(
      marks(
        [Set(weight: 100, reps: 5), Set(weight: 100, reps: 6)],
        plank: [Set(weight: 0, reps: 40), Set(weight: 0, reps: 60)],
      ),
      {
        0: {1},
        1: {1},
      },
    );
    // The heaviest set carries the lift's mark once there is one.
    expect(marks([Set(weight: 100, reps: 6), Set(weight: 105, reps: 3)]), {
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
