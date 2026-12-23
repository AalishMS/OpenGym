import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/utils/plan_stats.dart';
import 'package:gymapp/utils/statistics_format.dart';
import 'package:gymapp/widgets/history/history_journal_data.dart';

/// Every field of an achievement, so two can be compared by value.
Object describeRecord(RecordAchievement record) => (
  record.type,
  record.value,
  record.previousValue,
  record.setWeight,
  record.setReps,
  record.reps,
  record.exerciseIndex,
  record.setIndex,
);

void main() {
  const analytics = StatisticsAnalyticsService();

  WorkoutSession session({
    required String id,
    required DateTime date,
    String splitId = 'active',
    bool completed = true,
    DateTime? deletedAt,
    int? durationSeconds,
    String exerciseName = 'Bench Press',
    List<Set> sets = const [],
  }) => WorkoutSession(
    id: id,
    splitId: splitId,
    planName: 'Push Day',
    date: date,
    isCompleted: completed,
    deletedAt: deletedAt,
    durationSeconds: durationSeconds,
    exercises: [Exercise(name: exerciseName, sets: sets)],
  );

  test(
    'same-number weeks and duplicate slot logs all count; drafts and tombstones do not',
    () {
      final rows = [
        for (final id in ['b1-w1-log1', 'b1-w1-log2', 'b2-w1-log'])
          session(
            id: id,
            date: DateTime(2026, 9, 1),
            sets: [Set(weight: 100, reps: 5)],
          ).copyWith(
            planId: 'p',
            trainingWeekId: id.startsWith('b1') ? 'b1-w1' : 'b2-w1',
          ),
        session(id: 'draft', date: DateTime(2026, 9, 2), completed: false),
        session(
          id: 'deleted',
          date: DateTime(2026, 9, 3),
          deletedAt: DateTime(2026, 9, 4),
        ).copyWith(planId: 'p'),
      ];
      expect(analytics.eligibleSessions(rows), hasLength(3));
      expect(
        analytics
            .weeklyVolume(rows, now: DateTime(2026, 9, 1))
            .single
            .volumeLoad,
        1500,
      );
      final stat =
          PlanStat.compute([
            WorkoutPlan(id: 'p', name: 'Push Day', exercises: []),
          ], rows).single;
      expect(stat.sessionCount, 3);
      expect(stat.lastTrained, DateTime(2026, 9, 1));
      expect(stat.volumeKg, 1500);
    },
  );

  group('session calculations', () {
    test('calculates volume, performed sets, reps, duration, and e1RM', () {
      final workout = session(
        id: 'one',
        date: DateTime(2026, 9, 1),
        durationSeconds: 3600,
        sets: [
          Set(weight: 100, reps: 5),
          Set(weight: 0, reps: 12),
          Set(weight: 200, reps: 0),
        ],
      );

      final result = analytics.sessionStatistics(workout);
      expect(result.volumeLoad, 500);
      expect(result.totalSets, 2);
      expect(result.totalReps, 17);
      expect(result.durationSeconds, 3600);
      expect(
        StatisticsAnalyticsService.estimatedOneRepMax(
          workout.exercises.first.sets.first,
        ),
        closeTo(116.67, 0.01),
      );
      expect(
        StatisticsAnalyticsService.estimatedOneRepMax(
          Set(weight: 100, reps: 13),
        ),
        closeTo(140, 0.01),
      );
      expect(
        StatisticsAnalyticsService.estimatedOneRepMax(
          Set(weight: 100, reps: 21),
        ),
        0,
      );
      expect(
        StatisticsAnalyticsService.estimatedOneRepMax(Set(weight: 0, reps: 5)),
        0,
      );
    });

    test('keeps missing legacy duration distinct from zero', () {
      final result = analytics.sessionStatistics(
        session(id: 'legacy', date: DateTime(2026, 9, 1)),
      );
      expect(result.durationSeconds, isNull);
    });
  });

  group('record events', () {
    test('derives and groups genuine record types by exercise occurrence', () {
      final events = analytics.recordEvents([
        session(
          id: 'first',
          date: DateTime(2026, 8, 1),
          sets: [Set(weight: 80, reps: 8)],
        ),
        session(
          id: 'second',
          date: DateTime(2026, 8, 8),
          sets: [Set(weight: 85, reps: 8)],
        ),
      ]);

      final latest = events.first;
      expect(latest.session.id, 'second');
      expect(
        latest.achievements.map((item) => item.type),
        containsAll([
          RecordType.estimatedOneRepMax,
          RecordType.heaviestWeight,
          RecordType.repBest,
          RecordType.setVolume,
        ]),
      );
      expect(
        events.where((event) => event.session.id == 'second'),
        hasLength(1),
      );
    });

    test('historical edits and deletes change the derived record feed', () {
      final first = session(
        id: 'first',
        date: DateTime(2026, 8, 1),
        sets: [Set(weight: 80, reps: 5)],
      );
      final second = session(
        id: 'second',
        date: DateTime(2026, 8, 8),
        sets: [Set(weight: 90, reps: 5)],
      );
      expect(
        analytics.recordEvents([first, second]).first.session.id,
        'second',
      );

      final edited = session(
        id: 'second',
        date: DateTime(2026, 8, 8),
        sets: [Set(weight: 70, reps: 5)],
      );
      // The first workout only sets baselines, so a weaker second one leaves
      // no records at all.
      expect(analytics.recordEvents([first, edited]), isEmpty);

      final deleted = session(
        id: 'second',
        date: DateTime(2026, 8, 8),
        deletedAt: DateTime(2026, 8, 9),
        sets: [Set(weight: 90, reps: 5)],
      );
      expect(analytics.recordEvents([first, deleted]), isEmpty);
    });

    test('the first workout with a lift sets baselines and no records', () {
      final events = analytics.recordEvents([
        session(
          id: 'first',
          date: DateTime(2026, 8, 1),
          sets: [
            Set(weight: 60, reps: 5),
            Set(weight: 70, reps: 5),
            Set(weight: 80, reps: 8),
          ],
        ),
      ]);
      expect(events, isEmpty);
    });

    test('a heavier second workout is a record against the first', () {
      final events = analytics.recordEvents([
        session(
          id: 'first',
          date: DateTime(2026, 8, 1),
          sets: [Set(weight: 80, reps: 5)],
        ),
        session(
          id: 'second',
          date: DateTime(2026, 8, 8),
          sets: [
            Set(weight: 60, reps: 5),
            Set(weight: 85, reps: 5),
            Set(weight: 85, reps: 5),
          ],
        ),
      ]);
      final heaviest =
          events.single.achievements
              .where((item) => item.type == RecordType.heaviestWeight)
              .single;
      expect(events.single.session.id, 'second');
      expect(heaviest.value, 85);
      expect(heaviest.previousValue, 80);
      expect(heaviest.exerciseIndex, 0);
      // The first of two equal best sets broke the record.
      expect(heaviest.setIndex, 1);
      expect(
        events.single.achievements.map((item) => item.type),
        containsAll([
          RecordType.heaviestWeight,
          RecordType.estimatedOneRepMax,
          RecordType.repBest,
          RecordType.setVolume,
        ]),
      );
      // Each record is broken at most once per workout.
      expect(events.single.achievements, hasLength(4));
    });

    test(
      'a rep best must beat every set of as many reps or more before it',
      () {
        final base = session(
          id: 'base',
          date: DateTime(2026, 8, 1),
          sets: [Set(weight: 70, reps: 8)],
        );
        List<RecordAchievement> repBests(Set set) =>
            analytics
                .recordEvents([
                  base,
                  session(id: 'next', date: DateTime(2026, 8, 8), sets: [set]),
                ])
                .expand((event) => event.achievements)
                .where((item) => item.type == RecordType.repBest)
                .toList();

        expect(repBests(Set(weight: 70, reps: 5)), isEmpty);
        final best = repBests(Set(weight: 75, reps: 5)).single;
        expect(best.reps, 5);
        expect(best.value, 75);
        expect(best.previousValue, 70);
        // Nothing earlier was lifted for 10 or more reps, so there is no
        // 10-rep best to beat yet.
        expect(repBests(Set(weight: 60, reps: 10)), isEmpty);
      },
    );

    test('a set matched in the same workout is not a rep best', () {
      final events = analytics.recordEvents([
        session(
          id: 'base',
          date: DateTime(2026, 8, 1),
          sets: [Set(weight: 70, reps: 8)],
        ),
        session(
          id: 'next',
          date: DateTime(2026, 8, 8),
          sets: [Set(weight: 75, reps: 5), Set(weight: 75, reps: 8)],
        ),
      ]);
      final repBests = events.single.achievements.where(
        (item) => item.type == RecordType.repBest,
      );
      expect(repBests.map((item) => (item.reps, item.setIndex)), [(8, 1)]);
    });

    test('a heavy set with no reps is never a record', () {
      final events = analytics.recordEvents([
        session(
          id: 'base',
          date: DateTime(2026, 8, 1),
          sets: [Set(weight: 80, reps: 5)],
        ),
        session(
          id: 'next',
          date: DateTime(2026, 8, 8),
          sets: [Set(weight: 200, reps: 0), Set(weight: 80, reps: 5)],
        ),
      ]);
      expect(events, isEmpty);

      // Nor does a workout of only unperformed sets become the baseline.
      expect(
        analytics.recordEvents([
          session(
            id: 'skipped',
            date: DateTime(2026, 7, 1),
            sets: [Set(weight: 200, reps: 0)],
          ),
          session(
            id: 'first',
            date: DateTime(2026, 8, 1),
            sets: [Set(weight: 80, reps: 5)],
          ),
        ]),
        isEmpty,
      );
    });

    test('a lift logged twice in one workout yields one event', () {
      final events = analytics.recordEvents([
        session(
          id: 'base',
          date: DateTime(2026, 8, 1),
          sets: [Set(weight: 80, reps: 5)],
        ),
        WorkoutSession(
          id: 'next',
          splitId: 'active',
          planName: 'Push Day',
          date: DateTime(2026, 8, 8),
          exercises: [
            Exercise(name: 'Bench Press', sets: [Set(weight: 80, reps: 5)]),
            Exercise(name: 'Squat', sets: [Set(weight: 100, reps: 5)]),
            Exercise(name: ' bench press', sets: [Set(weight: 90, reps: 3)]),
          ],
        ),
      ]);
      final heaviest = events.single.achievements.firstWhere(
        (item) => item.type == RecordType.heaviestWeight,
      );
      expect(events.single.exerciseName, 'Bench Press');
      expect((heaviest.exerciseIndex, heaviest.setIndex), (2, 0));
    });

    test('an estimated 1RM needs an earlier one to beat', () {
      final events = analytics.recordEvents([
        session(
          id: 'high-reps',
          date: DateTime(2026, 8, 1),
          sets: [Set(weight: 40, reps: 15)],
        ),
        session(
          id: 'first-estimate',
          date: DateTime(2026, 8, 8),
          sets: [Set(weight: 45, reps: 10)],
        ),
      ]);
      expect(
        events.single.achievements.map((item) => item.type),
        isNot(contains(RecordType.estimatedOneRepMax)),
      );
    });

    test('session records match the full feed for that workout', () {
      final first = session(
        id: 'first',
        date: DateTime(2026, 8, 1),
        sets: [Set(weight: 80, reps: 5)],
      );
      final second = session(
        id: 'second',
        date: DateTime(2026, 8, 8),
        sets: [Set(weight: 85, reps: 5)],
      );
      final third = session(
        id: 'third',
        date: DateTime(2026, 8, 15),
        sets: [Set(weight: 90, reps: 5)],
      );
      final records = analytics.sessionRecords([third, first, second], second);
      expect(records.single.session.id, 'second');
      expect(
        records.single.achievements.map(describeRecord),
        analytics
            .recordEvents([first, second, third])
            .singleWhere((event) => event.session.id == 'second')
            .achievements
            .map(describeRecord),
      );
      expect(analytics.sessionRecords([first, second], first), isEmpty);
    });
  });

  group('exercise progress', () {
    test('returns one chronological point per matching workout', () {
      final progress = analytics.exerciseProgress(
        [
          session(
            id: 'new',
            date: DateTime(2026, 8, 8),
            sets: [Set(weight: 90, reps: 5), Set(weight: 0, reps: 0)],
          ),
          session(
            id: 'old',
            date: DateTime(2026, 8, 1),
            sets: [Set(weight: 80, reps: 5)],
          ),
        ],
        'Bench Press',
        ExerciseMetric.bestWeight,
      );

      expect(progress.points.map((point) => point.session.id), ['old', 'new']);
      expect(progress.currentValue, 90);
      expect(progress.change, 10);
      expect(progress.sessionCount, 2);
    });

    test('handles empty and single-point trends without invented change', () {
      final empty = analytics.exerciseProgress(
        const [],
        'Bench Press',
        ExerciseMetric.bestWeight,
      );
      expect(empty.points, isEmpty);
      expect(empty.change, isNull);

      final single = analytics.exerciseProgress(
        [
          session(
            id: 'only',
            date: DateTime(2026, 8, 1),
            sets: [Set(weight: 80, reps: 5)],
          ),
        ],
        'Bench Press',
        ExerciseMetric.bestWeight,
      );
      expect(single.currentValue, 80);
      expect(single.change, isNull);
    });

    test('omits e1RM points when no set is valid for estimation', () {
      final progress = analytics.exerciseProgress(
        [
          session(
            id: 'invalid',
            date: DateTime(2026, 8, 1),
            sets: [Set(weight: 100, reps: 25), Set(weight: 0, reps: 5)],
          ),
        ],
        'Bench Press',
        ExerciseMetric.estimatedOneRepMax,
      );
      expect(progress.points, isEmpty);
    });
  });

  group('one read of a mixed history', () {
    // Loaded, bodyweight, assisted and timed lifts, a lift done twice in one
    // workout, unfinished sets, and workouts with and without an ID.
    final random = Random(11);
    const names = ['Bench Press', 'Pull Up', 'Plank', 'Back Squat', 'My lift'];
    final history = [
      for (var day = 0; day < 60; day++)
        WorkoutSession(
          id: day % 9 == 0 ? null : 'w$day',
          splitId: 'active',
          planName: 'Day $day',
          date: DateTime(2026, 1, 1).add(Duration(days: day)),
          exercises: [
            for (var i = 0; i < 4; i++)
              Exercise(
                name: names[random.nextInt(names.length)],
                sets: [
                  for (var set = 0; set < 3; set++)
                    Set(
                      weight: (random.nextInt(12) - 3) * 10,
                      reps: random.nextInt(14),
                    ),
                ],
              ),
          ],
        ),
    ];

    Object describe(ExerciseProgress progress) => [
      progress.currentValue,
      progress.change,
      progress.bestSetWeight,
      progress.bestSetReps,
      progress.sessionCount,
      progress.fallback,
      for (final point in progress.points) ...[
        point.session.planName,
        point.value,
        point.bestSetWeight,
        point.bestSetReps,
      ],
    ];

    test('gives every lift what reading for it alone does', () {
      for (final metric in ExerciseMetric.values) {
        final lifts = analytics.liftSummaries(history, metric);
        expect(lifts, hasLength(names.length));
        for (final lift in lifts) {
          expect(
            describe(lift.progress),
            describe(
              analytics.exerciseProgress(history, lift.exerciseId!, metric),
            ),
            reason: '${lift.exerciseName} by $metric',
          );
        }
      }
    });

    test('gives every workout in History its own records', () {
      final records = analytics.recordEvents(history);
      expect(records, isNotEmpty);
      final journal = buildHistoryJournalData(history);
      final kept = buildHistoryJournalData(history, records: records);
      for (final data in [journal, kept]) {
        final rows = [for (final group in data.groups) ...group.workouts];
        expect(rows, hasLength(history.length));
        for (final row in rows) {
          expect(
            row.recordCount,
            analytics.sessionRecords(history, row.session).length,
            reason: row.session.planName,
          );
        }
      }
    });
  });

  group('statistics formatting', () {
    test('converts stored kilograms only at display time', () {
      expect(formatAnalyticsWeight(100, 'kg'), '100 kg');
      expect(formatAnalyticsWeight(100, 'lbs'), '220.5 lbs');
      expect(formatVolumeLoad(8420, 'kg'), '8.4 t');
      expect(formatVolumeLoad(500, 'kg'), '500 kg');
    });
  });
}
