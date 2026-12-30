import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/coach/coach_context_builder.dart';
import 'package:gymapp/services/exercise_catalog.dart';

import 'support/coach_fixtures.dart';
import 'support/hive_test_harness.dart';

final DateTime now = DateTime(2026, 10, 9, 18);
DateTime daysAgo(int days) => DateTime(now.year, now.month, now.day - days, 9);

final Split activeSplit = Split(
  id: kSplitId,
  name: 'Push Pull Legs',
  createdAt: DateTime(2026, 1, 1),
);
final Split otherSplit = Split(
  id: 'split-2',
  name: 'Strength',
  createdAt: DateTime(2026, 1, 1),
);

void main() {
  const builder = CoachContextBuilder();

  CoachContext build({List<WorkoutSession> sessions = const []}) =>
      builder.build(
        split: activeSplit,
        splits: [activeSplit, otherSplit],
        plans: [
          plan('push', 'Push', [
            template('Bench Press', [
              (8, 60),
              (8, 60),
              (6, 65),
            ], note: '  Pause the first rep '),
            template('Landmine Press', [(10, 20)]),
          ], position: 0),
          plan('legs', 'Legs', [
            ExerciseTemplate(name: 'Squat', sets: 3),
          ], position: 1),
          plan('elsewhere', 'Other', [
            template('Deadlift', [(5, 140)]),
          ], splitId: 'split-2'),
          plan('gone', 'Deleted', [
            template('Bench Press', [(5, 80)]),
          ], deletedAt: DateTime(2026, 9, 2)),
        ],
        sessions: sessions,
        now: now,
      );

  group('plans', () {
    test('only live plans of the active split get refs, in order', () {
      final context = build();
      final plans = context.json['plans'] as List;
      expect(plans.map((plan) => plan['ref']), ['p1', 'p2']);
      expect(plans.map((plan) => plan['name']), ['Push', 'Legs']);
      expect(context.snapshot.planForRef('p2')!.id, 'legs');
      expect(context.snapshot.planForRef('P1')!.id, 'push');
      expect(context.snapshot.planForRef('p3'), isNull);
      expect(context.snapshot.planVersions.keys, ['push', 'legs']);
    });

    test('sets are reps and weight; missing targets show as 8 at 0', () {
      final plans = build().json['plans'] as List;
      final bench = plans[0]['exercises'][0];
      expect(bench['sets'], [
        {'reps': 8, 'weight': 60},
        {'reps': 8, 'weight': 60},
        {'reps': 6, 'weight': 65},
      ]);
      expect(bench['note'], 'Pause the first rep');
      expect(plans[0]['exercises'][1].containsKey('note'), isFalse);
      expect(plans[1]['exercises'][0]['sets'], [
        {'reps': 8, 'weight': 0},
        {'reps': 8, 'weight': 0},
        {'reps': 8, 'weight': 0},
      ]);
    });

    test('a renamed exercise goes by its new name in plans and history, '
        'whatever the plan stored', () async {
      final harness = HiveTestHarness();
      await harness.open();
      addTearDown(harness.close);
      await ExerciseCatalog.rename('builtin:bench-press', 'Flat bench');

      final context = build(
        sessions: [
          session(daysAgo(3), {
            'Bench Press': [(5, 80)],
          }),
        ],
      );
      final plans = context.json['plans'] as List;
      expect(plans[0]['exercises'][0]['name'], 'Flat bench');
      expect((context.json['exercises'] as List).single['name'], 'Flat bench');
      // No longer a library name, so it is offered as one of the user's own.
      expect(context.snapshot.customExercises, [
        'Flat bench',
        'Landmine Press',
      ]);
    });
  });

  test('training counts completed sessions of this split only', () {
    final json =
        build(
          sessions: [
            session(daysAgo(1), {
              'Squat': [(5, 100)],
            }),
            session(daysAgo(10), {
              'Squat': [(5, 100)],
            }),
            session(daysAgo(60), {
              'Squat': [(5, 90)],
            }),
            session(daysAgo(2), {
              'Squat': [(5, 200)],
            }, isCompleted: false),
            session(daysAgo(3), {
              'Squat': [(5, 200)],
            }, deletedAt: DateTime(2026, 10, 8)),
            session(daysAgo(4), {
              'Squat': [(5, 200)],
            }, splitId: 'split-2'),
          ],
        ).json;
    expect(json['training'], {
      'sessionsLast4Weeks': 2,
      'sessionsPerWeek': 0.5,
      'firstWorkout': '2026-08-10',
      'lastWorkout': '2026-10-08',
    });
    final squat = (json['exercises'] as List).single;
    expect(squat['lastTopSet'], {'reps': 5, 'weight': 100});
  });

  test('session and set notes are never sent', () {
    final encoded = jsonEncode(
      build(
        sessions: [
          session(daysAgo(1), {
            'Squat': [(5, 100)],
          }, note: 'left knee felt odd'),
        ],
      ).json,
    );
    expect(encoded, isNot(contains('knee')));
  });

  group('exercise trends', () {
    ExerciseSummary summarize(List<WorkoutSession> sessions, String name) =>
        builder
            .summarizeExercises(sessions, now: now)
            .singleWhere((summary) => summary.name == name);

    List<WorkoutSession> squatHistory(double earlier, double recent) => [
      session(daysAgo(90), {
        'Squat': [(5, 80)],
      }),
      session(daysAgo(20), {
        'Squat': [(5, earlier)],
      }),
      session(daysAgo(16), {
        'Squat': [(5, earlier)],
      }),
      session(daysAgo(6), {
        'Squat': [(5, recent)],
      }),
      session(daysAgo(1), {
        'Squat': [(5, recent), (3, recent)],
      }),
    ];

    test('a lift is judged by its best sets before and in the last weeks', () {
      final history = squatHistory(100, 105);
      final newBest = squatHistory(200, 204.5);
      for (final (name, sessions, trend) in [
        ('2.5% up', history, ExerciseTrend.improving),
        ('the same', squatHistory(100, 100), ExerciseTrend.stalled),
        ('2% down', squatHistory(100, 98), ExerciseTrend.stalled),
        ('5% down', squatHistory(100, 95), ExerciseTrend.declining),
        ('a small step to a new best', newBest, ExerciseTrend.improving),
        (
          'a small step back to an old best',
          [
            session(daysAgo(60), {
              'Squat': [(5, 210)],
            }),
            ...newBest,
          ],
          ExerciseTrend.stalled,
        ),
        // As a block goes from sets of 8 to sets of 5.
        (
          'a heavier set for fewer reps',
          [
            for (final (day, reps, kg) in [
              (41, 8, 80.0),
              (27, 8, 85.0),
              (20, 8, 67.5),
              (13, 6, 90.0),
              (6, 5, 92.5),
            ])
              session(daysAgo(day), {
                'Squat': [(reps, kg)],
              }),
          ],
          ExerciseTrend.steady,
        ),
        (
          'an easy set at a new weight',
          [
            ...squatHistory(100, 100),
            session(daysAgo(3), {
              'Squat': [(8, 62.5)],
            }),
          ],
          ExerciseTrend.stalled,
        ),
        ('first trained lately', history.sublist(1), ExerciseTrend.newExercise),
        (
          'too few workouts',
          [history[0], history[2], history[4]],
          ExerciseTrend.notEnoughData,
        ),
        ('nothing lately', history.sublist(0, 1), ExerciseTrend.notRecent),
      ]) {
        expect(summarize(sessions, 'Squat').trend, trend, reason: name);
      }
    });

    test('each carries the one weight that fits how it is going', () {
      Map<String, dynamic> json(double earlier, double recent) =>
          summarize(squatHistory(earlier, recent), 'Squat').toJson();
      expect(json(100, 105), containsPair('next', 110));
      expect(json(100, 105), isNot(contains('deload')));
      // Nothing to raise a stalled or declining lift to.
      expect(json(100, 100), containsPair('deload', 90));
      expect(json(100, 100), isNot(contains('next')));
      expect(json(100, 95), containsPair('deload', 85));
      // Away from training, only the weight to come back at.
      final away = summarize(squatHistory(100, 105), 'Squat').toJson('kg', 30);
      expect(away, containsPair('comeback', 90));
      expect(away, isNot(contains('next')));
    });

    test('bodyweight work has no weight to propose', () {
      final pullUps = summarize([
        session(daysAgo(20), {
          'Pull-ups': [(8, 0)],
        }),
        session(daysAgo(2), {
          'Pull-ups': [(10, 0)],
        }),
      ], 'Pull-ups');
      expect(pullUps.toJson(), isNot(contains('next')));
      expect(pullUps.toJson('kg', 30), isNot(contains('comeback')));
    });
  });
}
