import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/coach_proposal.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/coach/coach_training_log.dart';

import 'support/coach_fixtures.dart';

final DateTime today = DateTime(2026, 10, 9, 18);
DateTime daysAgo(int days) =>
    DateTime(today.year, today.month, today.day - days, 9);

CoachTrainingLog log(List<WorkoutSession> sessions, {String unit = 'kg'}) =>
    CoachTrainingLog(sessions: sessions, today: today, unit: unit);

void main() {
  final training = [
    session(daysAgo(1), {
      'Bench Press': [(5, 80), (5, 80), (4, 80)],
      'Plank': [(45, 0), (60, 0)],
      'Pull-ups': [(8, -20), (10, 0)],
    }),
    session(daysAgo(8), {
      'Bench Press': [(5, 77.5)],
      'Squat': [(5, 100)],
    }),
    session(daysAgo(40), {
      'Bench Press': [(3, 85)],
    }),
  ];

  group('how sets read', () {
    test('weight x reps, with bodyweight, help and holds told apart', () {
      final workout = log(training).recent(1).single;
      expect(workout['date'], '2026-10-08');
      expect(workout['exercises'], {
        'Bench Press': '80x5, 80x5, 80x4',
        'Plank': '45s, 60s',
        'Pull-ups': '-20x8, BWx10',
      });
    });

    test('someone who lifts in pounds reads pounds', () {
      final workout =
          log([
            session(daysAgo(1), {
              'Bench Press': [(5, 61.23496995)],
            }),
          ], unit: 'lbs').recent(1).single;
      expect(workout['exercises'], {'Bench Press': '135x5'});
    });

    test('an exercise done twice in a workout keeps both rounds of sets', () {
      final workout = session(daysAgo(1), {
        'Bench Press': [(8, 60)],
        'Squat': [(5, 100)],
      });
      workout.exercises.add(
        Exercise(name: 'Bench Press', sets: [gym.Set(reps: 12, weight: 40)]),
      );
      expect(CoachTrainingLog.workoutJson(workout, 'kg')['exercises'], {
        'Bench Press': '60x8, 40x12',
        'Squat': '100x5',
      });
    });

    test('notes are never in it', () {
      final noted = log([
        session(daysAgo(1), {
          'Squat': [(5, 100)],
        }, note: 'private note'),
      ]);
      for (final kind in CoachLookupKind.values) {
        expect(
          jsonEncode(noted.answer(CoachLookup(kind, exercise: 'Squat'))),
          isNot(contains('private note')),
        );
      }
    });
  });

  group('exercise history', () {
    Map<String, dynamic> history(
      String exercise, {
      DateTime? from,
      DateTime? to,
    }) => log(training).answer(
      CoachLookup(
        CoachLookupKind.exerciseHistory,
        exercise: exercise,
        from: from,
        to: to,
      ),
    );

    test('every workout with it, newest first, and its bests', () {
      final answer = history('bench press');
      expect(answer['exercise'], 'Bench Press');
      expect(answer['timesTrained'], 3);
      expect(answer['firstTrained'], '2026-08-30');
      expect(
        [for (final workout in answer['workouts'] as List) workout['date']],
        ['2026-10-08', '2026-10-01', '2026-08-30'],
      );
      expect((answer['best'] as Map)['heaviest'], '85x3 on 2026-08-30');
      expect((answer['best'] as Map)['est1rm'], '93.5 on 2026-08-30');
    });

    test('a date range narrows the workouts, not the bests', () {
      final answer = history(
        'Bench Press',
        from: DateTime(2026, 10, 1),
        to: DateTime(2026, 10, 1),
      );
      expect((answer['workouts'] as List).single['sets'], '77.5x5');
      expect(answer['timesTrained'], 3);
    });

    test('one never logged says so, and names what was', () {
      final answer = history('Incline Bench Press');
      expect(answer['error'], contains('Never logged'));
      expect(answer['closest'], contains('Bench Press'));
      expect(answer.containsKey('workouts'), isFalse);
    });

    test('a long history is cut, and says how much is missing', () {
      final years = log([
        for (var day = 0; day < 40; day++)
          session(daysAgo(day), {
            'Squat': [(5, 100)],
          }),
      ]);
      final answer = years.answer(
        const CoachLookup(CoachLookupKind.exerciseHistory, exercise: 'Squat'),
      );
      expect(
        answer['workouts'],
        hasLength(CoachTrainingLog.maxHistorySessions),
      );
      expect(answer['olderWorkoutsLeftOut'], 10);
    });
  });

  test('workouts in a range are listed set by set', () {
    final answer = log(training).answer(
      CoachLookup(
        CoachLookupKind.workouts,
        from: DateTime(2026, 10, 1),
        to: DateTime(2026, 10, 8),
      ),
    );
    expect(answer['count'], 2);
    expect(
      [for (final workout in answer['workouts'] as List) workout['date']],
      ['2026-10-08', '2026-10-01'],
    );
  });

  test('records give each lift its best sets, most trained first', () {
    final lifts =
        log(
              training,
            ).answer(const CoachLookup(CoachLookupKind.records))['lifts']
            as List;
    expect(lifts.first['exercise'], 'Bench Press');
    final plank = lifts.singleWhere((lift) => lift['exercise'] == 'Plank');
    expect(plank['longestHold'], '60s on 2026-10-08');
    expect(plank.containsKey('est1rm'), isFalse);
  });

  test('volume goes week by week back from today', () {
    final weeks =
        log(training).answer(
              CoachLookup(CoachLookupKind.volume, from: DateTime(2026, 9, 26)),
            )['weeks']
            as List;
    expect(weeks, hasLength(2));
    expect(weeks.first['to'], '2026-10-09');
    expect(weeks.first['workouts'], 1);
    expect((weeks.first['setsByMuscle'] as Map)['Chest'], 3);
    expect(weeks.last['workouts'], 1);
  });

  test('sets for each muscle are weekly averages of the last four weeks', () {
    final muscles = log(training).muscles();
    // Four sets in four weeks, one in the four before.
    expect(muscles['Chest'], {'setsPerWeek': 1, 'previous4Weeks': 0.3});
    expect(muscles['Legs'], {'setsPerWeek': 0.3, 'previous4Weeks': 0});
  });

  test('a chart needs two workouts to draw a line', () {
    final both = log(training);
    final bench = both.progress(
      const CoachChartRef('bench press', CoachChartMetric.strength),
    );
    expect(bench!.points, hasLength(3));
    for (final name in ['Squat', 'Deadlift']) {
      expect(
        both.progress(CoachChartRef(name, CoachChartMetric.strength)),
        isNull,
      );
    }
  });
}
