import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/utils/statistics_format.dart';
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
        [RecordType.estimatedOneRepMax, RecordType.mostReps],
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

  group('more reps or more weight', () {
    /// What [sets] in one workout beat after [history], a set per workout.
    List<RecordAchievement> beaten(
      List<(double, int)> history,
      List<(double, int)> sets,
    ) => [
      for (final event in analytics
          .recordJudge([
            for (final (i, (weight, reps)) in history.indexed)
              workout('w$i', i + 1, [
                lift('Bench Press', bench, [Set(weight: weight, reps: reps)]),
              ]),
          ])
          .recordsFor(
            workout('c', 28, [
              lift('Bench Press', bench, [
                for (final (weight, reps) in sets)
                  Set(weight: weight, reps: reps),
              ]),
            ]),
          ))
        ...event.achievements,
    ];

    test('what is a record, and what is not', () {
      const cases = <(List<(double, int)>, (double, int), bool)>[
        ([(70, 8)], (70, 12), true),
        ([(70, 8)], (70, 13), true),
        ([(70, 8)], (70, 25), true),
        ([(70, 12)], (70, 13), true),
        ([(72.5, 5)], (70, 12), true),
        ([(72.5, 5)], (70, 13), true),
        ([(100, 5), (60, 15)], (65, 15), true),
        ([(100, 5), (60, 15)], (65, 16), true),
        ([(100, 5), (70, 10)], (70, 12), true),
        // The easier set of the two.
        ([(100, 5)], (70, 8), false),
        ([(70, 13), (40, 10)], (40, 14), false),
        // Matched before.
        ([(70, 8), (70, 13)], (70, 13), false),
        ([(60, 5), (70, 20)], (70, 12), false),
        // Assisted.
        ([(-20, 8)], (-20, 9), true),
        ([(-20, 8)], (-15, 9), true),
        ([(-20, 8)], (0, 9), true),
        ([(-20, 8)], (-25, 10), false),
      ];
      for (final (history, set, record) in cases) {
        expect(
          beaten(history, [set]),
          record ? isNotEmpty : isEmpty,
          reason: '$set after $history',
        );
      }
    });

    test('most reps names what it beat, behind the estimated max', () {
      final longer = beaten([(70, 12)], [(70, 13)]).single;
      expect(longer.type, RecordType.mostReps);
      expect((longer.value, longer.previousValue), (13, 12));
      expect(
        formatRecord(longer, 'kg'),
        'Most reps · 70 kg × 13, up from 12 reps',
      );
      expect(formatRecordGain(longer, 'kg'), 'Up from 12 reps');

      expect(beaten([(72.5, 5)], [(70, 13)]).map((a) => a.type), [
        RecordType.estimatedOneRepMax,
      ]);
      expect(beaten([(70, 8)], [(70, 13), (72, 5)]).map((a) => a.type), [
        RecordType.heaviestWeight,
        RecordType.estimatedOneRepMax,
        RecordType.mostReps,
        RecordType.repBest,
      ]);

      // Assisted and bodyweight sets read as reps alone.
      for (final weight in [-20.0, 0.0]) {
        final reps = beaten([(-20, 8)], [(weight, 9)]).single;
        expect(formatRecord(reps, 'kg'), 'Most reps · 9 reps, up from 8 reps');
      }
    });

    test('most reps goes to the longest set that qualifies', () {
      // 60 × 20 is longer, but lighter than the 70 × 12 to beat.
      final best = beaten([(70, 12)], [(60, 20), (70, 13)]).single;
      expect((best.type, best.setIndex), (RecordType.mostReps, 1));
      // On equal reps the heavier set, then the first.
      expect(
        beaten(
          [(70, 12)],
          [(70, 13), (72, 13), (72, 13)],
        ).singleWhere((a) => a.type == RecordType.mostReps).setIndex,
        1,
      );
    });

    test('of two sets that tie, the one with more reps has the mark', () {
      for (final (history, sets, type) in [
        // A long set's estimate stops at its first 12 reps.
        ((70.0, 8), [(70.0, 12), (70.0, 13)], RecordType.estimatedOneRepMax),
        ((80.0, 5), [(85.0, 3), (85.0, 5)], RecordType.heaviestWeight),
      ]) {
        final best = beaten([history], sets).first;
        expect((best.type, best.setIndex), (type, 1));
      }
    });

    test('the same weight typed and worked out can gain reps', () {
      final typed = unitToKilograms(225, 'lbs');
      final suggested = unitToKilograms(220, 'lbs') + unitToKilograms(5, 'lbs');
      for (final (before, now) in [(typed, suggested), (suggested, typed)]) {
        expect(beaten([(before, 12)], [(now, 13)]).map((a) => a.type), [
          RecordType.mostReps,
        ]);
      }
    });

    test('a workout lists bodyweight reps once on an assisted lift', () {
      expect(beaten([(-20, 8), (0, 5)], [(0, 9)]).map((a) => a.type), [
        RecordType.mostReps,
      ]);
    });

    test('a better set never loses a record, a matched one never is one', () {
      void check(List<double> weights, List<int> counts) {
        final sets = [
          for (final weight in weights)
            for (final reps in counts) (weight, reps),
        ];
        final histories = [
          for (final a in sets) ...[
            [a],
            for (final b in sets) ...[
              [a, b],
              for (final c in sets) [a, b, c],
            ],
          ],
        ];
        for (final history in histories) {
          final judge = analytics.recordJudge([
            for (final (i, (weight, reps)) in history.indexed)
              workout('w$i', i + 1, [
                lift('Bench Press', bench, [Set(weight: weight, reps: reps)]),
              ]),
          ]);
          final records = {
            for (final (weight, reps) in sets)
              if (judge
                  .recordsFor(
                    workout('c', 28, [
                      lift('Bench Press', bench, [
                        Set(weight: weight, reps: reps),
                      ]),
                    ]),
                  )
                  .isNotEmpty)
                (weight, reps),
          };
          for (final (weight, reps) in sets) {
            final record = records.contains((weight, reps));
            if (record &&
                history.any((set) => set.$1 >= weight && set.$2 >= reps)) {
              fail('$weight × $reps was matched in $history');
            }
            if (!record) continue;
            for (final better in sets) {
              if (better.$1 >= weight &&
                  better.$2 >= reps &&
                  !records.contains(better)) {
                fail('$weight × $reps is a record after $history, not $better');
              }
            }
          }
        }
      }

      check([60, 70, 72.5], [5, 12, 13, 21]);
      check([-30, -20, 0], [5, 8, 12, 13]);
    });
  });
}
