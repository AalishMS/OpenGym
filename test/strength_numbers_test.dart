import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/utils/statistics_format.dart';
import 'package:gymapp/utils/weight_units.dart';

/// High-rep sets in strength trends, records that stay put, and assisted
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

    test('a lift trained at 13+ reps now has a strength trend', () {
      final progress = analytics.exerciseProgress(
        [
          workout('a', 1, bench, [Set(weight: 50, reps: 15)]),
          workout('b', 8, bench, [Set(weight: 60, reps: 14)]),
          workout('c', 15, bench, [Set(weight: 60, reps: 8)]),
        ],
        bench,
        ExerciseMetric.estimatedOneRepMax,
      );
      expect(progress.points.map((p) => p.value), [
        closeTo(70, 0.01),
        closeTo(84, 0.01),
        closeTo(76, 0.01),
      ]);
      expect(progress.fallback, ProgressFallback.none);
    });

    test('block gains include 13+ rep lifts', () {
      // A lift first trained at 15 reps used to have no starting estimate.
      final sessions = [
        workout('a', 1, bench, [Set(weight: 50, reps: 15)]),
        workout('b', 8, bench, [Set(weight: 70, reps: 5)]),
      ];
      final progress = analytics.exerciseProgress(
        sessions,
        bench,
        ExerciseMetric.estimatedOneRepMax,
      );
      expect(progress.change, closeTo(81.67 - 70, 0.01));
    });
  });

  group('records do not move for high-rep sets', () {
    test('a 15-rep set in old history is not a new estimated 1RM', () {
      final w1 = workout('w1', 1, bench, [Set(weight: 60, reps: 10)]); // 80
      final w2 = workout('w2', 8, bench, [Set(weight: 60, reps: 15)]);
      final w3 = workout('w3', 15, bench, [Set(weight: 65, reps: 10)]); // 86.7
      final all = [w1, w2, w3];

      expect(types(w2, all), isNot(contains(RecordType.estimatedOneRepMax)));
      // The bar for w3 is w1's 80, not a 15-rep estimate from w2.
      final w3Events = analytics.sessionRecords(all, w3);
      final e1rm = w3Events
          .expand((e) => e.achievements)
          .singleWhere((a) => a.type == RecordType.estimatedOneRepMax);
      expect(e1rm.previousValue, closeTo(80, 0.01));
      expect(e1rm.value, closeTo(86.67, 0.01));
    });

    test('a 20-rep set does not beat a heavy triple', () {
      final heavy = workout('a', 1, bench, [Set(weight: 100, reps: 3)]); // 110
      final light = workout('b', 8, bench, [Set(weight: 80, reps: 3)]);
      final high = workout('c', 15, bench, [Set(weight: 90, reps: 20)]);
      final all = [heavy, light, high];
      expect(types(high, all), isNot(contains(RecordType.estimatedOneRepMax)));
    });

    test('records for existing history equal the pre-change rules', () {
      // Mixed history: only the e1RM judge could have been affected by the
      // trend change, and it still reads 1-12 reps only.
      final history = [
        workout('a', 1, bench, [
          Set(weight: 60, reps: 12),
          Set(weight: 40, reps: 18),
        ]),
        workout('b', 8, bench, [Set(weight: 62, reps: 12)]),
        workout('c', 15, bench, [Set(weight: 45, reps: 25)]),
        workout('d', 22, bench, [Set(weight: 64, reps: 12)]),
      ];
      double round2(double? value) => (value! * 100).roundToDouble() / 100;
      final e1rm = [
        for (final event in analytics.recordEvents(history))
          for (final a in event.achievements)
            if (a.type == RecordType.estimatedOneRepMax)
              (event.session.id, round2(a.value), round2(a.previousValue)),
      ];
      expect(e1rm, [('d', 89.6, 86.8), ('b', 86.8, 84.0)]);
    });

    test('the live judge agrees with recordEvents', () {
      final history = [
        workout('a', 1, bench, [Set(weight: 60, reps: 10)]),
        workout('b', 8, bench, [Set(weight: 60, reps: 15)]),
      ];
      final candidate = workout('c', 15, bench, [Set(weight: 65, reps: 10)]);
      final live = analytics.recordJudge(history).recordsFor(candidate);
      final all = analytics.sessionRecords([...history, candidate], candidate);
      expect(
        live.expand((e) => e.achievements).map((a) => (a.type, a.value)),
        all.expand((e) => e.achievements).map((a) => (a.type, a.value)),
      );
    });
  });

  group('assisted lifts', () {
    List<WorkoutSession> assisted(List<List<Set>> sessions) => [
      for (final (i, sets) in sessions.indexed)
        workout('s$i', 1 + i * 7, pullUp, sets),
    ];

    test('classifies sets by the sign of the weight', () {
      expect(
        StatisticsAnalyticsService.isAssistedSet(Set(weight: -20, reps: 5)),
        isTrue,
      );
      expect(
        StatisticsAnalyticsService.isBodyweightSet(Set(weight: -20, reps: 5)),
        isFalse,
      );
      expect(
        StatisticsAnalyticsService.isBodyweightSet(Set(weight: 0, reps: 5)),
        isTrue,
      );
      expect(
        StatisticsAnalyticsService.assistanceOf(Set(weight: -20, reps: 5)),
        20,
      );
      expect(
        StatisticsAnalyticsService.estimatedOneRepMax(
          Set(weight: -20, reps: 5),
        ),
        0,
      );
    });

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

    test('reps and sets still count every assisted set', () {
      final history = assisted([
        [Set(weight: -20, reps: 8), Set(weight: -20, reps: 6)],
      ]);
      final reps = analytics.exerciseProgress(
        history,
        pullUp,
        ExerciseMetric.totalReps,
      );
      expect(reps.fallback, ProgressFallback.none);
      expect(reps.points.single.value, 14);
      final sets = analytics.exerciseProgress(
        history,
        pullUp,
        ExerciseMetric.totalSets,
      );
      expect(sets.points.single.value, 2);
    });

    test('at the same assistance, more reps is the better set', () {
      final progress = analytics.exerciseProgress(
        assisted([
          [Set(weight: -10, reps: 5), Set(weight: -10, reps: 9)],
        ]),
        pullUp,
        ExerciseMetric.bestWeight,
      );
      expect(progress.bestSetReps, 9);
      expect(progress.bestSetWeight, -10);
    });

    test('going unassisted shows as bodyweight, not as a regression', () {
      final progress = analytics.exerciseProgress(
        assisted([
          [Set(weight: -10, reps: 8)],
          [Set(weight: 0, reps: 8)],
        ]),
        pullUp,
        ExerciseMetric.bestWeight,
      );
      expect(progress.points.map((p) => p.value), [10, 0]);
      expect(progress.change, -10);
      expect(
        formatProgressValue(
          0,
          ExerciseMetric.bestWeight,
          progress.fallback,
          'kg',
        ),
        'Bodyweight',
      );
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
          RecordType.setVolume,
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

    test('a lift that was never assisted behaves as before', () {
      final w = [
        workout('a', 1, bench, [Set(weight: 0, reps: 5)]),
        workout('b', 8, bench, [Set(weight: 0, reps: 8)]),
        workout('c', 15, bench, [Set(weight: 20, reps: 5)]),
      ];
      expect(types(w[1], w), [RecordType.mostReps]);
      expect(types(w[2], w), [RecordType.heaviestWeight]);
    });
  });

  group('units', () {
    test('assistance is stored in kg and shown in the chosen unit', () {
      const stored = -20.0; // 20 kg
      expect(
        formatSetSummary(stored, 8, 'kg', timed: false),
        '8 reps · 20 kg assist',
      );
      expect(
        formatSetSummary(stored, 8, 'lbs', timed: false),
        '8 reps · 44 lbs assist',
      );
      expect(
        formatProgressValue(
          20,
          ExerciseMetric.bestWeight,
          ProgressFallback.assistance,
          'lbs',
        ),
        '44 lbs assist',
      );
      expect(
        progressAxisUnit(
          ExerciseMetric.bestWeight,
          ProgressFallback.assistance,
          'lbs',
        ),
        'lbs',
      );
      expect(
        progressValueIsWeight(
          ExerciseMetric.bestWeight,
          ProgressFallback.assistance,
        ),
        isTrue,
      );
    });

    test('typed pounds still convert to kilograms for storage', () {
      expect(unitToKilograms(44.09, 'lbs'), closeTo(20, 0.01));
      expect(unitToKilograms(-44.09, 'lbs'), closeTo(-20, 0.01));
      expect(kilogramsToUnit(100, 'lbs'), closeTo(220.46, 0.01));
    });
  });
}
