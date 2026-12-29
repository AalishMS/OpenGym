import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/data/exercise_library.dart';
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

  CoachContext build({
    List<WorkoutSession> sessions = const [],
    List<Split>? splits,
  }) => builder.build(
    split: activeSplit,
    splits: splits ?? [activeSplit, otherSplit],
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

    test('custom exercises are names outside the library', () {
      final context = build(
        sessions: [
          session(daysAgo(3), {
            'Cable Woodchop': [(12, 15)],
            'Custom Cable Drill': [(10, 12)],
            'bench press': [(5, 80)],
          }),
        ],
      );
      expect(context.snapshot.customExercises, [
        'Custom Cable Drill',
        'Landmine Press',
      ]);
      expect(context.json['customExercises'], [
        'Custom Cable Drill',
        'Landmine Press',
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

  test('the header carries the split, unit, date, and library names', () {
    final json = build().json;
    expect(json['today'], '2026-10-09');
    expect(json['weightUnit'], 'kg');
    expect(json['split'], {
      'name': 'Push Pull Legs',
      'splitCount': 2,
      'maxSplits': 5,
    });
    expect(json['library'], ExerciseLibrary.allExercises);
    expect(json['library'], everyElement(isA<String>()));
  });

  test('deleted splits do not count toward the split total', () {
    final deleted = otherSplit.copyWith(deletedAt: DateTime(2026, 9, 1));
    final context = build(splits: [activeSplit, deleted]);
    expect(context.snapshot.splitNames, ['Push Pull Legs']);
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

    test('a gain above 2.5% is improving', () {
      final squat = summarize(squatHistory(100, 105), 'Squat');
      expect(squat.trend, ExerciseTrend.improving);
      expect(squat.metric, 'e1rm');
      expect(squat.bestEarlier, 116.7);
      expect(squat.bestRecent, 122.5);
      expect(squat.sessionsInWindow, 4);
      expect(squat.lastTopSet.reps, 5);
      expect(squat.lastTopSet.kg, 105);
    });

    test('a change within 2.5% is stalled', () {
      expect(
        summarize(squatHistory(100, 100), 'Squat').trend,
        ExerciseTrend.stalled,
      );
      expect(
        summarize(squatHistory(100, 98), 'Squat').trend,
        ExerciseTrend.stalled,
      );
    });

    test('a heavier set for fewer reps is steady, not stalled', () {
      // As a block goes from sets of 8 to sets of 5: the estimated 1RM barely
      // moves, and the bar has never been heavier.
      final squat = summarize([
        session(daysAgo(41), {
          'Squat': [(8, 80)],
        }),
        session(daysAgo(27), {
          'Squat': [(8, 85), (8, 85)],
        }),
        session(daysAgo(20), {
          'Squat': [(8, 67.5)],
        }),
        session(daysAgo(13), {
          'Squat': [(6, 90), (5, 90)],
        }),
        session(daysAgo(6), {
          'Squat': [(5, 92.5), (4, 92.5)],
        }),
      ], 'Squat');
      expect(squat.trend, ExerciseTrend.steady);
      final json = squat.toJson();
      expect(json, containsPair('trend', 'steady'));
      expect(json, isNot(contains('deload')));
      expect(json, isNot(contains('next')));
    });

    test('a lighter set for reps never done is steady too', () {
      final history = [
        ...squatHistory(100, 100).take(3),
        session(daysAgo(5), {
          'Squat': [(9, 90)],
        }),
      ];
      expect(summarize(history, 'Squat').trend, ExerciseTrend.steady);
    });

    test('more reps past the estimate are not a stall', () {
      // Above 12 reps the estimated 1RM stops rising with the reps.
      final facePull = summarize([
        for (final (day, reps) in [(40, 15), (20, 15), (16, 15), (3, 18)])
          session(daysAgo(day), {
            'Face Pull': [(reps, 20)],
          }),
      ], 'Face Pull');
      expect(facePull.trend, ExerciseTrend.steady);
    });

    test('an easy set at a new weight hides no stall', () {
      final history = [
        ...squatHistory(100, 100),
        session(daysAgo(3), {
          'Squat': [(8, 62.5)],
        }),
      ];
      expect(summarize(history, 'Squat').trend, ExerciseTrend.stalled);
    });

    test('the earlier set comes with the day it was first done', () {
      expect(
        summarize(squatHistory(100, 100), 'Squat').toJson()['earlierSet'],
        {'date': coachDate(daysAgo(20)), 'reps': 5, 'weight': 100},
      );
      final onlyRecent = summarize([
        session(daysAgo(3), {
          'Squat': [(5, 100)],
        }),
      ], 'Squat');
      expect(onlyRecent.toJson(), isNot(contains('earlierSet')));
    });

    test('a small step up is improving when it is a new best', () {
      // 5 kg on a 200 kg leg press is 2.4%, and nothing like a stall.
      final press = summarize(squatHistory(200, 204.5), 'Squat');
      expect(press.trend, ExerciseTrend.improving);
      expect(press.toJson(), contains('next'));
      expect(press.toJson(), isNot(contains('deload')));
    });

    test('a small step back to an old best is still stalled', () {
      final history = [
        session(daysAgo(60), {
          'Squat': [(5, 210)],
        }),
        ...squatHistory(200, 204.5),
      ];
      expect(summarize(history, 'Squat').trend, ExerciseTrend.stalled);
    });

    test('a drop beyond 2.5% is declining', () {
      expect(
        summarize(squatHistory(100, 95), 'Squat').trend,
        ExerciseTrend.declining,
      );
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

    test('an exercise first trained inside the window is new', () {
      final squat = summarize(squatHistory(100, 105).sublist(1), 'Squat');
      expect(squat.trend, ExerciseTrend.newExercise);
    });

    test('fewer than three sessions in the window is not enough data', () {
      final history = squatHistory(100, 105);
      final squat = summarize([history[0], history[2], history[4]], 'Squat');
      expect(squat.trend, ExerciseTrend.notEnoughData);
    });

    test('one empty half is not enough data', () {
      final history = squatHistory(100, 105);
      final squat = summarize([
        history[0],
        history[1],
        history[2],
        session(daysAgo(18), {
          'Squat': [(5, 100)],
        }),
      ], 'Squat');
      expect(squat.trend, ExerciseTrend.notEnoughData);
      expect(squat.bestRecent, isNull);
    });

    test('nothing in the window is not recent', () {
      final squat = summarize([
        session(daysAgo(40), {
          'Squat': [(5, 100)],
        }),
      ], 'Squat');
      expect(squat.trend, ExerciseTrend.notRecent);
      expect(squat.metric, isNull);
      expect(squat.bestRecent, isNull);
      expect(squat.toJson()['lastDate'], '2026-08-30');
    });

    test('bodyweight work is measured in reps', () {
      final pullUps = summarize([
        session(daysAgo(60), {
          'Pull-ups': [(5, 0)],
        }),
        session(daysAgo(20), {
          'Pull-ups': [(8, 0)],
        }),
        session(daysAgo(15), {
          'Pull-ups': [(8, 0), (7, 0)],
        }),
        session(daysAgo(2), {
          'Pull-ups': [(10, 0)],
        }),
      ], 'Pull-ups');
      expect(pullUps.metric, 'reps');
      expect(pullUps.bestEarlier, 8);
      expect(pullUps.bestRecent, 10);
      expect(pullUps.trend, ExerciseTrend.improving);
      expect(pullUps.toJson()['bestRecent'], 10);
      expect(pullUps.earlierSet?.reps, 8);
    });

    test('the top set is the heaviest, with more reps breaking a tie', () {
      final bench = summarize([
        session(daysAgo(1), {
          'Bench Press': [(10, 60), (5, 80), (6, 80), (12, 50)],
        }),
      ], 'Bench Press');
      expect(bench.lastTopSet.reps, 6);
      expect(bench.lastTopSet.kg, 80);
    });

    test('names merge ignoring case and keep the latest spelling', () {
      final summaries = builder.summarizeExercises([
        session(daysAgo(10), {
          'squat': [(5, 100)],
        }),
        session(daysAgo(1), {
          'Squat ': [(5, 100)],
        }),
      ], now: now);
      expect(summaries.single.name, 'Squat');
      expect(summaries.single.sessionsInWindow, 2);
    });

    test('unperformed sets are ignored', () {
      final summaries = builder.summarizeExercises([
        session(daysAgo(1), {
          'Squat': [(0, 0), (0, 0)],
          'Leg Press': [(10, 150)],
        }),
      ], now: now);
      expect(summaries.map((s) => s.name), ['Leg Press']);
    });

    test('the most recent 25 exercises are kept, newest first', () {
      final sessions = [
        for (var day = 0; day < 30; day++)
          session(daysAgo(day), {
            'Custom $day': [(10, 10)],
          }),
      ];
      final summaries = builder.summarizeExercises(sessions, now: now);
      expect(summaries, hasLength(CoachContextBuilder.maxExercises));
      expect(summaries.first.name, 'Custom 0');
      expect(summaries.last.name, 'Custom 24');
    });
  });
}
