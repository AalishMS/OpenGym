import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/coach/coach_context_builder.dart';
import 'package:gymapp/services/coach/coach_insights.dart';

import 'support/coach_fixtures.dart';

final DateTime now = DateTime(2026, 10, 9, 18);
DateTime daysAgo(int days) => DateTime(now.year, now.month, now.day - days, 9);

void main() {
  final fullBody = plan('full', 'Full Body', [
    template('Bench Press', [(5, 80)]),
    template('Squat', [(5, 100)]),
    template('Barbell Row', [(8, 60)]),
    template('Overhead Press', [(8, 40)]),
  ]);

  List<CoachInsight> insights(
    List<WorkoutSession> sessions, {
    List<WorkoutPlan>? plans,
    Map<String, CoachBlockPlace> blocks = const {},
  }) {
    final split = Split(
      id: kSplitId,
      name: 'Mine',
      createdAt: DateTime(2026, 1, 1),
    );
    return CoachInsights.of(
      const CoachContextBuilder().build(
        split: split,
        splits: [split],
        plans: plans ?? [fullBody],
        sessions: sessions,
        now: now,
        blocks: blocks,
      ),
    );
  }

  /// Twice a week for [weeks] weeks up to [until] days ago. Each lift moves by
  /// its own step a week; one left out isn't trained.
  List<WorkoutSession> trained(
    Map<String, double> steps, {
    int weeks = 6,
    int until = 2,
  }) => [
    for (var day = until; day < weeks * 7; day += 3)
      session(daysAgo(day), {
        for (final MapEntry(key: name, value: step) in steps.entries)
          name: [(5, 100 - step * (day / 7))],
      }),
  ];

  List<CoachInsightKind> kinds(List<CoachInsight> found) => [
    for (final insight in found) insight.kind,
  ];

  const everything = {
    'Bench Press': 0.0,
    'Squat': 3.0,
    'Barbell Row': 3.0,
    'Overhead Press': 3.0,
  };

  test('an empty log has nothing to say', () {
    expect(insights(const []), isEmpty);
  });

  test('a stalled lift and an improving one are pointed out', () {
    final found = insights(trained(everything));
    expect(kinds(found), [
      CoachInsightKind.stalled,
      CoachInsightKind.improving,
    ]);
    expect(found.first.title, 'Bench Press has stalled');
    expect(found.first.prompt, contains('Bench Press'));
  });

  test('of the stalled lifts, the one that moved least is named', () {
    final found = insights(
      trained(const {
        'Overhead Press': 0.3,
        'Bench Press': 0.0,
        'Squat': 3.0,
        'Barbell Row': 3.0,
      }),
    );
    expect(found.first.title, 'Bench Press has stalled');
    expect(found.first.detail, contains('the same as two weeks before'));
  });

  test('of the lifts going up, the heaviest of the most trained is named', () {
    final found = insights([
      for (var day = 2; day < 42; day += 3)
        session(daysAgo(day), {
          'Overhead Press': [(8, 40 - day / 7)],
          'Squat': [(5, 140 - day / 7 * 3)],
          'Barbell Row': [(8, 60 - day / 7)],
        }),
    ]);
    expect(
      found.singleWhere((i) => i.kind == CoachInsightKind.improving).title,
      'Squat is going up',
    );
  });

  test('a lift no plan has any more is left alone', () {
    final found = insights(trained({...everything, 'Leg Press': -4.0}));
    expect(kinds(found), isNot(contains(CoachInsightKind.declining)));
  });

  test('after a break nothing else is worth saying', () {
    final found = insights(trained(everything, until: 20));
    expect(kinds(found), [CoachInsightKind.comeback]);
    expect(found.single.detail, '20 days since your last workout');
    expect(found.single.prompt, contains('20 days'));
  });

  test('a workout finished today or yesterday comes first', () {
    final found = insights(trained(everything, until: 1));
    expect(found.first.kind, CoachInsightKind.lastWorkout);
    expect(found.first.detail, 'Finished yesterday');
    expect(found, hasLength(3));
  });

  test('a big muscle group nobody trained is missing', () {
    final found = insights(trained(const {'Bench Press': 3.0, 'Squat': 3.0}));
    expect(found.first.title, 'No back in four weeks');
  });

  test('custom exercises might be the missing work, so nothing is claimed', () {
    final found = insights(
      trained(const {'Bench Press': 3.0, 'Squat': 3.0, 'Garage rows': 3.0}),
    );
    expect(kinds(found), isNot(contains(CoachInsightKind.missingMuscle)));
  });

  test(
    'the last week of a block is worth a look, once every plan is in it',
    () {
      final second = plan('second', 'Second', [
        template('Squat', [(5, 100)]),
      ]);
      CoachBlockPlace at(int week) =>
          CoachBlockPlace(block: 'Strength', week: week, weeks: 4);
      bool ending(int first, int other) => kinds(
        insights(
          trained(everything),
          plans: [fullBody, second],
          blocks: {'full': at(first), 'second': at(other)},
        ),
      ).contains(CoachInsightKind.blockEnding);

      expect(ending(4, 4), isTrue);
      expect(ending(4, 3), isFalse);
    },
  );
}
