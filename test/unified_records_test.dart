import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/utils/weight_units.dart';

/// Live marks, logged-workout editing, the summary after Finish, History,
/// Stats and the Dashboard all read one record definition. These tests pin
/// them together.
void main() {
  const analytics = StatisticsAnalyticsService();
  const bench = 'builtin:bench-press';
  const plank = 'builtin:plank';

  WorkoutSession workout(
    String id,
    int day,
    List<Exercise> exercises, {
    bool completed = true,
  }) => WorkoutSession(
    id: id,
    splitId: 'split',
    planId: 'plan',
    planName: 'Push',
    date: DateTime(2026, 3, day),
    isCompleted: completed,
    exercises: exercises,
  );

  Exercise lift(String name, String? id, List<Set> sets) =>
      Exercise(name: name, exerciseId: id, sets: sets);

  List<(RecordType, double, double?, int?, int?)> flat(
    Iterable<RecordEvent> events,
  ) => [
    for (final event in events)
      for (final a in event.achievements)
        (a.type, a.value, a.previousValue, a.exerciseIndex, a.setIndex),
  ];

  group('RecordJudge judges a candidate exactly like recordEvents', () {
    final history = [
      workout('w1', 1, [
        lift('Bench Press', bench, [Set(weight: 100, reps: 5)]),
        lift('Plank', plank, [Set(weight: 0, reps: 45)]),
        lift('Pull-ups', 'builtin:pull-ups', [Set(weight: 0, reps: 10)]),
      ]),
      workout('w2', 8, [
        lift('Bench Press', bench, [Set(weight: 90, reps: 8)]),
      ]),
    ];
    final candidates = <String, WorkoutSession>{
      'heavier sets, zero-rep set ignored': workout('c', 15, [
        lift('Bench Press', bench, [
          Set(weight: 105, reps: 5),
          Set(weight: 110, reps: 3),
          Set(weight: 150, reps: 0),
        ]),
      ]),
      'rep best needs to beat N-or-more reps': workout('c', 15, [
        lift('Bench Press', bench, [Set(weight: 90, reps: 5)]),
      ]),
      'longest hold only, even with weight': workout('c', 15, [
        lift('Front hold', plank, [Set(weight: 10, reps: 60)]),
      ]),
      'added load after bodyweight': workout('c', 15, [
        lift('Pull-ups', 'builtin:pull-ups', [Set(weight: 10, reps: 6)]),
      ]),
      'a first-time lift is a baseline': workout('c', 15, [
        lift('Squat', 'builtin:squat', [Set(weight: 140, reps: 5)]),
      ]),
    };
    test('for every kind of set', () {
      for (final MapEntry(key: name, value: candidate) in candidates.entries) {
        final judged = analytics.recordJudge(history).recordsFor(candidate);
        final reference = analytics.sessionRecords([
          ...history,
          candidate,
        ], candidate);
        expect(flat(judged), flat(reference), reason: name);
      }
    });

    test('the rules the cases above pin', () {
      List<(RecordType, double, double?, int?, int?)> judge(String name) =>
          flat(analytics.recordJudge(history).recordsFor(candidates[name]!));
      // One heaviest weight for the workout's top set, never the zero-rep one.
      expect(
        judge(
          'heavier sets, zero-rep set ignored',
        ).where((r) => r.$1 == RecordType.heaviestWeight),
        [(RecordType.heaviestWeight, 110.0, 100.0, 0, 1)],
      );
      // 90 × 5 does not beat 100 × 5 (or 90 × 8, which has more reps).
      expect(judge('rep best needs to beat N-or-more reps'), isEmpty);
      expect(judge('longest hold only, even with weight'), [
        (RecordType.longestHold, 60.0, 45.0, 0, 0),
      ]);
      expect(judge('added load after bodyweight'), [
        (RecordType.heaviestWeight, 10.0, 0.0, 0, 0),
      ]);
      expect(judge('a first-time lift is a baseline'), isEmpty);
    });
  });

  group('no record without a real gain', () {
    List<(RecordType, double, double?, int?, int?)> after(
      List<List<Set>> workouts, {
      String name = 'Bench Press',
      String id = bench,
    }) => flat(
      analytics.recordEvents([
        for (final (i, sets) in workouts.indexed)
          workout('w$i', i + 1, [lift(name, id, sets)]),
      ]),
    );

    test('the same weight typed and worked out', () {
      final typed = unitToKilograms(225, 'lbs');
      final suggested = unitToKilograms(220, 'lbs') + unitToKilograms(5, 'lbs');
      expect(typed, isNot(suggested));
      for (final pair in [
        [typed, suggested],
        [suggested, typed],
      ]) {
        expect(
          after([
            for (final kg in pair) [Set(weight: kg, reps: 5)],
          ]),
          isEmpty,
        );
      }
    });

    test('more weight × reps without a best', () {
      expect(
        after([
          [Set(weight: 100, reps: 5)],
          [Set(weight: 70, reps: 8)],
        ]),
        isEmpty,
      );
      // One more rep at the same weight raises the estimated max.
      expect(
        after([
          [Set(weight: 100, reps: 5)],
          [Set(weight: 100, reps: 6)],
        ]).map((r) => r.$1),
        [RecordType.estimatedOneRepMax],
      );
    });

    test('two sets with the same estimated max', () {
      final types = after([
        [Set(weight: 80, reps: 10)],
        [Set(weight: 100, reps: 2)],
      ]).map((r) => r.$1);
      expect(types, isNot(contains(RecordType.estimatedOneRepMax)));
      expect(types, contains(RecordType.heaviestWeight));
    });

    test('unassisted reps done before any assistance', () {
      List<(RecordType, double, double?, int?, int?)> pullUps(List<Set> sets) =>
          after(
            [
              for (final set in sets) [set],
            ],
            name: 'Pull-ups',
            id: 'builtin:pull-ups',
          );
      expect(
        pullUps([
          Set(weight: 0, reps: 5),
          Set(weight: -20, reps: 8),
          Set(weight: 0, reps: 5),
        ]),
        isEmpty,
      );
      expect(
        pullUps([
          Set(weight: 10, reps: 5),
          Set(weight: -20, reps: 8),
          Set(weight: 0, reps: 5),
        ]),
        isEmpty,
      );
      // Reps never done without help before are still one.
      expect(
        pullUps([
          Set(weight: 0, reps: 5),
          Set(weight: -20, reps: 8),
          Set(weight: 0, reps: 8),
        ]).map((r) => (r.$1, r.$2, r.$3)),
        contains((RecordType.repBest, 0, -20)),
      );
    });
  });
}
