import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/utils/statistics_format.dart';

/// High-rep sets in strength trends and in records, and assisted
/// lifts (assistance stored as a negative weight in kg).
void main() {
  const analytics = StatisticsAnalyticsService();
  const bench = 'Bench Press';
  const pullUp = 'Assisted Pull-Up';

  WorkoutSession workout(String id, int day, String name, List<Set> sets) =>
      WorkoutSession(
        id: id,
        splitId: 'split',
        planId: 'plan',
        planName: 'Day',
        date: DateTime(2026, 3, day),
        isCompleted: true,
        exercises: [Exercise(name: name, sets: sets)],
      );

  Iterable<RecordType> types(
    WorkoutSession session,
    List<WorkoutSession> all,
  ) => analytics
      .sessionRecords(all, session)
      .expand((event) => event.achievements)
      .map((a) => a.type);

  group('high-rep estimates', () {
    test('1-12 reps are plain Epley, as they always were', () {
      for (final (reps, expected) in [(1, 103.33), (5, 116.67), (12, 140.0)]) {
        expect(
          StatisticsAnalyticsService.estimatedOneRepMax(
            Set(weight: 100, reps: reps),
          ),
          closeTo(expected, 0.01),
        );
      }
    });

    test('13-20 reps count, capped at the 12-rep estimate', () {
      for (final reps in [13, 15, 20]) {
        final estimate = StatisticsAnalyticsService.estimatedOneRepMax(
          Set(weight: 100, reps: reps),
        );
        expect(estimate, closeTo(140, 0.01));
        // Plain Epley would have claimed more.
        expect(estimate, lessThanOrEqualTo(100 * (1 + reps / 30)));
      }
    });

    test('past 20 reps a set is volume only', () {
      expect(
        StatisticsAnalyticsService.estimatedOneRepMax(
          Set(weight: 100, reps: 21),
        ),
        0,
      );
      final progress = analytics.exerciseProgress(
        [
          workout('a', 1, bench, [Set(weight: 40, reps: 25)]),
        ],
        bench,
        ExerciseMetric.estimatedOneRepMax,
      );
      expect(progress.points, isEmpty);
    });
  });

  group('a record counts a long set as its first 12 reps', () {
    test('a 15-rep set is a new estimated 1RM and raises the bar', () {
      final w1 = workout('w1', 1, bench, [Set(weight: 60, reps: 10)]); // 80
      final w2 = workout('w2', 8, bench, [Set(weight: 60, reps: 15)]);
      final w3 = workout('w3', 15, bench, [Set(weight: 65, reps: 10)]); // 86.7
      final all = [w1, w2, w3];

      final long = analytics
          .sessionRecords(all, w2)
          .expand((e) => e.achievements)
          .singleWhere((a) => a.type == RecordType.estimatedOneRepMax);
      expect(long.previousValue, closeTo(80, 0.01));
      // 60 × 12, where plain Epley would have claimed 90.
      expect(long.value, closeTo(84, 0.01));
      // So the bar for w3 is w2's 84, neither w1's 80 nor that 90.
      final w3Events = analytics.sessionRecords(all, w3);
      final e1rm = w3Events
          .expand((e) => e.achievements)
          .singleWhere((a) => a.type == RecordType.estimatedOneRepMax);
      expect(e1rm.previousValue, closeTo(84, 0.01));
      expect(e1rm.value, closeTo(86.67, 0.01));
    });

    test('past 20 reps too, where a trend has no estimate', () {
      final set = Set(weight: 100, reps: 25);
      expect(
        StatisticsAnalyticsService.recordOneRepMax(set),
        closeTo(140, 0.01),
      );
      expect(StatisticsAnalyticsService.estimatedOneRepMax(set), 0);
    });
  });

  group('assisted lifts', () {
    List<WorkoutSession> assisted(List<List<Set>> sessions) => [
      for (final (i, sets) in sessions.indexed)
        workout('s$i', 1 + i * 7, pullUp, sets),
    ];

    test('less assistance is progress in every weight measure', () {
      final history = assisted([
        [Set(weight: -20, reps: 8)],
        [Set(weight: -15, reps: 8)],
        [Set(weight: -10, reps: 8)],
      ]);
      for (final metric in [
        ExerciseMetric.estimatedOneRepMax,
        ExerciseMetric.bestWeight,
        ExerciseMetric.bestSetVolume,
        ExerciseMetric.sessionVolume,
      ]) {
        final progress = analytics.exerciseProgress(history, pullUp, metric);
        expect(
          progress.fallback,
          ProgressFallback.assistance,
          reason: '$metric',
        );
        expect(progress.points.map((p) => p.value), [20, 15, 10]);
        expect(progress.change, -10);
        expect(progress.lowerIsBetter, isTrue);
      }
    });

    test('assisted and loaded history do not share a line', () {
      final history = assisted([
        [Set(weight: -10, reps: 8)],
        [Set(weight: 10, reps: 5)],
        [Set(weight: 12.5, reps: 5)],
      ]);
      final e1rm = analytics.exerciseProgress(
        history,
        pullUp,
        ExerciseMetric.estimatedOneRepMax,
      );
      expect(e1rm.fallback, ProgressFallback.none);
      expect(e1rm.points.map((p) => p.session.id), ['s1', 's2']);
      final best = analytics.exerciseProgress(
        history,
        pullUp,
        ExerciseMetric.bestWeight,
      );
      expect(best.points.map((p) => p.value), [10, 12.5]);
      // The assisted workout still counts its reps.
      final reps = analytics.exerciseProgress(
        history,
        pullUp,
        ExerciseMetric.totalReps,
      );
      expect(reps.points.map((p) => p.value), [8, 5, 5]);
    });

    test('assistance adds no volume, and never subtracts it', () {
      final session = workout('v', 1, pullUp, [
        Set(weight: -20, reps: 8),
        Set(weight: 10, reps: 5),
      ]);
      expect(analytics.sessionStatistics(session).volumeLoad, 50);
      expect(
        analytics
            .weeklyVolume([session], now: DateTime(2026, 3, 1))
            .single
            .volumeLoad,
        50,
      );
    });

    test(
      'records: less assistance for the same reps, never loaded records',
      () {
        final w = assisted([
          [Set(weight: -20, reps: 8)], // baseline
          [Set(weight: -15, reps: 8)], // less help: record
          [Set(weight: -15, reps: 8)], // same: none
          [Set(weight: -15, reps: 6)], // fewer reps, same help: none
          [Set(weight: -25, reps: 10)], // more help, more reps: nothing to beat
          [Set(weight: -10, reps: 6)], // beats -15 for 6 or more
          [Set(weight: 0, reps: 5)], // no help at all beats it too
        ]);
        Iterable<RecordType> at(int i) => types(w[i], w);
        expect(at(1), [RecordType.repBest]);
        expect(at(2), isEmpty);
        expect(at(3), isEmpty);
        expect(at(4), isEmpty);
        expect(at(5), [RecordType.repBest]);
        expect(at(6), contains(RecordType.repBest));
        for (final type in [
          RecordType.heaviestWeight,
          RecordType.estimatedOneRepMax,
        ]) {
          expect([for (final s in w) ...types(s, w)], isNot(contains(type)));
        }

        final second =
            analytics.sessionRecords(w, w[1]).single.achievements.single;
        expect(second.value, -15);
        expect(second.previousValue, -20);
        expect(formatRecordValue(second, 'kg'), '15 kg assist');
        expect(formatRecordPreviousValue(second, 'kg'), '20 kg assist');
        final last =
            analytics.sessionRecords(w, w[6]).single.achievements.single;
        expect(formatRecordValue(last, 'kg'), 'Bodyweight');
      },
    );

    test('assisted reps never feed the bodyweight most-reps record', () {
      final w = assisted([
        [Set(weight: 0, reps: 5)],
        [Set(weight: -10, reps: 12)],
      ]);
      expect(types(w[1], w), isNot(contains(RecordType.mostReps)));
    });
  });
}
