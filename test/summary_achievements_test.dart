import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/summary_achievements.dart';

WorkoutSession log(String id, int day, List<Exercise> exercises) =>
    WorkoutSession(
      id: id,
      date: DateTime(2026, 11, day),
      planName: 'Pull',
      planId: 'pull',
      splitId: 'split',
      exercises: exercises,
    );

Exercise lift(String name, String id, List<gym.Set> sets) =>
    Exercise(name: name, exerciseId: id, sets: sets);

void main() {
  test('a first set without help leads, records follow the shared judge', () {
    final history = [
      log('a', 1, [
        lift('Pull-ups', 'builtin:pull-ups', [gym.Set(weight: -20, reps: 8)]),
      ]),
      log('b', 3, [
        lift('Pull-ups', 'builtin:pull-ups', [gym.Set(weight: -10, reps: 8)]),
      ]),
    ];
    final today = log('c', 5, [
      lift('Pull-ups', 'builtin:pull-ups', [gym.Set(weight: 0, reps: 5)]),
    ]);
    final found = summaryAchievements(today, history, unit: 'kg');
    expect(found.first.title, 'First unassisted');
    expect(found.first.detail, contains('Pull-ups'));
  });

  test('more reps at the same load, and a round-number load', () {
    final history = [
      // An older, stronger row: today's is no record, only better than last
      // time at the same load.
      log('old', 1, [
        lift('Row', 'builtin:barbell-row', [gym.Set(weight: 70, reps: 10)]),
      ]),
      log('a', 2, [
        lift('Bench Press', 'builtin:bench-press', [
          gym.Set(weight: 95, reps: 5),
          gym.Set(weight: 80, reps: 8),
        ]),
        lift('Row', 'builtin:barbell-row', [gym.Set(weight: 60, reps: 8)]),
      ]),
    ];
    final today = log('b', 3, [
      lift('Bench Press', 'builtin:bench-press', [
        gym.Set(weight: 100, reps: 1),
      ]),
      lift('Row', 'builtin:barbell-row', [gym.Set(weight: 60, reps: 10)]),
    ]);
    expect(today.date.isAfter(history.last.date), isTrue);
    final found = summaryAchievements(today, history, unit: 'kg');
    final titles = found.map((a) => a.title).toList();
    // A set's figures stay together: non-breaking spaces never wrap.
    expect(titles, contains('First 100\u00A0kg'));
    expect(titles, contains('+2 reps'));
    final gain = found.singleWhere((a) => a.title == '+2 reps');
    expect(gain.repGain, isTrue);
    expect(gain.lift, isNotNull);
    expect(gain.detail, 'Barbell Row · 60\u00A0kg\u00A0×\u00A010');
    // Strongest first.
    for (var i = 1; i < found.length; i++) {
      expect(found[i - 1].rank, greaterThanOrEqualTo(found[i].rank));
    }
  });

  test('the same work at less effort, and nothing for a quiet workout', () {
    final history = [
      log('a', 1, [
        lift('Squat', 'builtin:squat', [gym.Set(weight: 100, reps: 5, rpe: 9)]),
      ]),
      log('b', 2, [
        lift('Squat', 'builtin:squat', [gym.Set(weight: 100, reps: 5, rpe: 9)]),
      ]),
    ];
    final easier = log('c', 4, [
      lift('Squat', 'builtin:squat', [gym.Set(weight: 100, reps: 5, rpe: 8)]),
    ]);
    expect(
      summaryAchievements(easier, history, unit: 'kg').map((a) => a.title),
      contains('Same work, less effort'),
    );
    final same = log('d', 4, [
      lift('Squat', 'builtin:squat', [gym.Set(weight: 90, reps: 5)]),
    ]);
    expect(summaryAchievements(same, history, unit: 'kg'), isEmpty);
  });

  test('identical sets earn no rep or effort gain against each other', () {
    final session = log('a', 1, [
      lift('Squat', 'builtin:squat', [
        gym.Set(weight: 75, reps: 10, rpe: 7),
        gym.Set(weight: 75, reps: 8, rpe: 9),
      ]),
    ]);
    final same = session.copyWith(id: 'b', date: DateTime(2026, 11, 2));
    expect(summaryAchievements(same, [session], unit: 'kg'), isEmpty);
  });

  test('a weight increase after five matching sessions is a breakthrough', () {
    WorkoutSession squat(int day, double kg) => log('workout-$day', day, [
      lift('Squat', 'builtin:squat', [gym.Set(weight: kg, reps: 5)]),
    ]);
    // An older, heavier squat: today is no all-time record.
    final history = [
      log('old', 0, [
        lift('Squat', 'builtin:squat', [gym.Set(weight: 90, reps: 5)]),
      ]),
      for (var i = 1; i <= 5; i++) squat(i, 75),
    ];
    final earned = summaryAchievements(squat(6, 77.5), history, unit: 'kg');
    expect(
      earned.map((a) => a.title),
      contains('First increase in six workouts'),
    );
  });

  test('a new heaviest weight is not also a breakthrough', () {
    WorkoutSession squat(int day, double kg) => log('workout-$day', day, [
      lift('Squat', 'builtin:squat', [gym.Set(weight: kg, reps: 5)]),
    ]);
    final history = [for (var i = 1; i <= 5; i++) squat(i, 75)];
    final titles = summaryAchievements(
      squat(6, 77.5),
      history,
      unit: 'kg',
    ).map((a) => a.title);
    expect(titles, contains('New heaviest weight'));
    expect(titles, isNot(contains('First increase in six workouts')));
  });

  test('less effort needs an RPE on both sides of every set', () {
    final history = [
      log('a', 1, [
        lift('Squat', 'builtin:squat', [
          gym.Set(weight: 100, reps: 8, rpe: 8),
          gym.Set(weight: 100, reps: 8, rpe: 9),
          gym.Set(weight: 100, reps: 8, rpe: 10),
        ]),
      ]),
      // An older, heavier squat, so today holds no record.
      log('old', 0, [
        lift('Squat', 'builtin:squat', [gym.Set(weight: 140, reps: 8)]),
      ]),
    ];
    final partial = log('b', 2, [
      lift('Squat', 'builtin:squat', [
        gym.Set(weight: 100, reps: 8, rpe: 7),
        gym.Set(weight: 100, reps: 8),
        gym.Set(weight: 100, reps: 8),
      ]),
    ]);
    expect(
      summaryAchievements(partial, history, unit: 'kg').map((a) => a.title),
      isNot(contains('Same work, less effort')),
    );
    final full = log('c', 2, [
      lift('Squat', 'builtin:squat', [
        gym.Set(weight: 100, reps: 8, rpe: 7),
        gym.Set(weight: 100, reps: 8, rpe: 9),
        gym.Set(weight: 100, reps: 8, rpe: 10),
      ]),
    ]);
    expect(
      summaryAchievements(full, history, unit: 'kg').map((a) => a.title),
      contains('Same work, less effort'),
    );
  });

  test('a round number of added load says it is added', () {
    final history = [
      log('a', 1, [
        lift('Pull-ups', 'builtin:pull-ups', [gym.Set(weight: 30, reps: 5)]),
      ]),
    ];
    final today = log('b', 2, [
      lift('Pull-ups', 'builtin:pull-ups', [gym.Set(weight: 40, reps: 3)]),
    ]);
    final titles = summaryAchievements(
      today,
      history,
      unit: 'kg',
    ).map((a) => a.title);
    expect(titles, contains('First +40\u00A0kg'));
    expect(titles, isNot(contains('First 40\u00A0kg')));
  });

  test('workout-count milestones', () {
    final history = [
      for (var i = 1; i <= 9; i++)
        log('h$i', i, [
          lift('Squat', 'builtin:squat', [gym.Set(weight: 50, reps: 5)]),
        ]),
    ];
    final tenth = log('x', 20, [
      lift('Squat', 'builtin:squat', [gym.Set(weight: 40, reps: 5)]),
    ]);
    expect(
      summaryAchievements(tenth, history, unit: 'kg').map((a) => a.title),
      contains('10th workout'),
    );
  });
}
