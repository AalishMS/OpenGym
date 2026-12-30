import 'package:flutter_test/flutter_test.dart';

import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/utils/statistics_format.dart';

void main() {
  const analytics = StatisticsAnalyticsService();

  WorkoutSession workout(String id, int day, List<Exercise> exercises) =>
      WorkoutSession(
        id: id,
        date: DateTime(2026, 9, day),
        planName: 'Upper',
        isCompleted: true,
        exercises: exercises,
      );

  WorkoutSession lift(String id, int day, String name, List<Set> sets) =>
      workout(id, day, [Exercise(name: name, sets: sets)]);

  List<RecordAchievement> achievements(List<WorkoutSession> sessions) =>
      analytics.recordEvents(sessions).expand((e) => e.achievements).toList();

  group('bodyweight lifts', () {
    test('stay listed and charted in Exercise progress, as reps', () {
      final sessions = [
        lift('a', 1, 'Pull-ups', [Set(weight: 0, reps: 8)]),
        lift('b', 3, 'Pull-ups', [
          Set(weight: 0, reps: 10),
          Set(weight: 0, reps: 7),
        ]),
        lift('c', 5, 'Bench Press', [Set(weight: 80, reps: 5)]),
      ];
      for (final metric in [
        ExerciseMetric.estimatedOneRepMax,
        ExerciseMetric.bestWeight,
        ExerciseMetric.bestSetVolume,
        ExerciseMetric.sessionVolume,
      ]) {
        final lifts = analytics.liftSummaries(sessions, metric);
        expect(lifts.map((lift) => lift.exerciseName), [
          'Bench Press',
          'Pull-ups',
        ], reason: '$metric');
        final pullUps = lifts.last.progress;
        expect(pullUps.fallback, ProgressFallback.bestReps);
        expect(pullUps.points.map((point) => point.value), [8, 10]);
        expect(pullUps.change, 2);
        expect(lifts.first.progress.fallback, ProgressFallback.none);
      }
      // Reps and sets already describe a bodyweight lift.
      final reps = analytics.exerciseProgress(
        sessions,
        'pull-ups',
        ExerciseMetric.totalReps,
      );
      expect(reps.fallback, ProgressFallback.none);
      expect(reps.points.map((point) => point.value), [8, 17]);
    });

    test('a lift with any loaded set in range keeps its measure', () {
      final sessions = [
        lift('a', 1, 'Dips', [Set(weight: 0, reps: 12)]),
        lift('b', 3, 'Dips', [Set(weight: 10, reps: 8)]),
      ];
      final progress = analytics.exerciseProgress(
        sessions,
        'Dips',
        ExerciseMetric.bestWeight,
      );
      expect(progress.fallback, ProgressFallback.none);
      expect(progress.points.map((point) => point.value), [0, 10]);
    });

    test('most reps needs an earlier bodyweight set to beat', () {
      final first = lift('a', 1, 'Push-ups', [
        Set(weight: 0, reps: 10),
        Set(weight: 0, reps: 15),
      ]);
      final better = lift('b', 3, 'Push-ups', [
        Set(weight: 0, reps: 12),
        Set(weight: 0, reps: 18),
        Set(weight: 0, reps: 18),
      ]);
      final worse = lift('c', 5, 'Push-ups', [Set(weight: 0, reps: 17)]);
      expect(achievements([first]), isEmpty);
      final records = achievements([first, better, worse]);
      expect(records, hasLength(1));
      final record = records.single;
      expect(record.type, RecordType.mostReps);
      expect(record.value, 18);
      expect(record.previousValue, 15);
      expect(record.setWeight, 0);
      expect(record.setIndex, 1);
      expect(
        analytics.recordEvents([first, better, worse]).single.session,
        better,
      );
    });

    test('the first loaded set after bodyweight workouts sets baselines', () {
      final sessions = [
        lift('a', 1, 'Pull-ups', [Set(weight: 0, reps: 12)]),
        lift('b', 3, 'Pull-ups', [Set(weight: 10, reps: 8)]),
      ];
      // Added load after performed bodyweight sets is a heaviest weight over
      // a baseline of 0, as the live mark has always shown. Set volume, rep
      // bests and 1RM have nothing of their own kind to beat yet.
      final first = achievements(sessions);
      expect(first.map((record) => record.type), [RecordType.heaviestWeight]);
      expect(first.single.previousValue, 0);
      expect(first.single.value, 10);
      final next = [
        ...sessions,
        lift('c', 5, 'Pull-ups', [Set(weight: 12.5, reps: 8)]),
      ];
      // Newest first: the third workout breaks every weighted record, then
      // the second workout's heaviest weight over the bodyweight baseline.
      expect(achievements(next).map((record) => record.type), [
        RecordType.heaviestWeight,
        RecordType.estimatedOneRepMax,
        RecordType.repBest,
        RecordType.setVolume,
        RecordType.heaviestWeight,
      ]);
      expect(achievements(next).first.previousValue, 10);
    });
  });

  group('timed lifts', () {
    test('count as sets but not as reps, volume or a 1RM', () {
      final session = workout('a', 1, [
        Exercise(
          name: 'Plank',
          sets: [Set(weight: 0, reps: 60), Set(weight: 10, reps: 45)],
        ),
        Exercise(name: 'Bench Press', sets: [Set(weight: 80, reps: 5)]),
      ]);
      final stats = analytics.sessionStatistics(session);
      expect(stats.totalSets, 3);
      expect(stats.totalReps, 5);
      expect(stats.volumeLoad, 400);
      expect(
        analytics
            .weeklyVolume(
              [session],
              exerciseName: 'plank',
              now: DateTime(2026, 9, 1),
            )
            .single
            .volumeLoad,
        0,
      );
    });

    test('earn only a longest hold, after a baseline', () {
      final sessions = [
        lift('a', 1, 'Side Plank', [Set(weight: 0, reps: 45)]),
        lift('b', 3, 'Side Plank', [
          Set(weight: 10, reps: 30),
          Set(weight: 0, reps: 70),
        ]),
        lift('c', 5, 'side plank ', [Set(weight: 20, reps: 60)]),
      ];
      final records = achievements(sessions);
      expect(records, hasLength(1));
      expect(records.single.type, RecordType.longestHold);
      expect(records.single.value, 70);
      expect(records.single.previousValue, 45);
      expect(records.single.setIndex, 1);
      expect(achievements(sessions.take(1).toList()), isEmpty);
    });
  });

  test('print a set by what it measures', () {
    expect(formatSetSummary(80, 5, 'kg', timed: false), '80 kg × 5');
    expect(formatSetSummary(0, 12, 'kg', timed: false), '12 reps');
    expect(formatSetSummary(0, 45, 'kg', timed: true), '45 s');
    expect(formatSetSummary(10, 90, 'kg', timed: true), '10 kg · 1:30');
  });
}
