import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/coach_proposal.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/services/coach/proposal_diff.dart';

import 'support/coach_fixtures.dart';

CoachExercise coachExercise(
  String name,
  List<(int, double)> sets, {
  bool custom = false,
}) => CoachExercise(
  name: name,
  sets: [for (final (reps, kg) in sets) CoachSet(reps: reps, kg: kg)],
  custom: custom,
);

/// The plan's exercises as the Coach would echo them back.
List<CoachExercise> echo(WorkoutPlan plan) => [
  for (final exercise in plan.exercises)
    CoachExercise(
      name: exercise.name,
      sets: coachSetsOf(exercise),
      note: coachNote(exercise.note),
    ),
];

ProposalDiff diff(List<CoachPlan> plans) => ProposalDiff.compute(
  ValidatedProposal(
    target: CoachTarget.activeSplit,
    newSplitName: null,
    plans: plans,
    removedPlans: const [],
    snapshot: snapshot([for (final p in plans) p.existing!]),
  ),
);

void main() {
  final push = plan('push', 'Push', [
    template('Bench Press', [(8, 60), (8, 60), (8, 60)]),
    template('Overhead Press', [(8, 40), (8, 40)]),
    template('Lateral Raise', [(12, 8), (12, 8)], note: 'Slow'),
    template('Tricep Pushdown', [(12, 25), (12, 25)]),
  ]);

  test('a plan sent back as it was is unchanged, legacy targets included', () {
    final legacy = plan('legacy', 'Legs', [
      ExerciseTemplate(name: 'Squat', sets: 2),
    ]);
    final result = diff([
      CoachPlan(existing: push, name: 'Push', exercises: echo(push)),
      CoachPlan(
        existing: legacy,
        name: 'Legs',
        exercises: [
          coachExercise('Squat', [(8, 0), (8, 0)]),
        ],
      ),
    ]);
    expect(result.hasChanges, isFalse);
  });

  test('edits report sets, notes, additions, removals, and a rename', () {
    final result = diff([
      CoachPlan(
        existing: push,
        name: 'Push A',
        exercises: [
          coachExercise('bench press', [(5, 70), (5, 70), (5, 70)]),
          coachExercise('Overhead Press', [(8, 40), (8, 40)]),
          coachExercise('Lateral Raise', [(12, 8), (12, 8)]),
          coachExercise('Sled Push', [(1, 100)], custom: true),
        ],
      ),
    ]);
    final plan = result.plans.single;
    expect(plan.kind, DiffKind.changed);
    expect(plan.name, 'Push A');
    expect(plan.previousName, 'Push');
    expect(plan.existing, same(push));

    final byName = {for (final e in plan.exercises) e.name: e};
    expect(plan.exercises.map((e) => e.name), [
      'bench press',
      'Overhead Press',
      'Lateral Raise',
      'Sled Push',
      'Tricep Pushdown',
    ]);

    final bench = byName['bench press']!;
    expect(bench.kind, DiffKind.changed);
    expect(bench.setsChanged, isTrue);
    expect(bench.before.first, const CoachSet(reps: 8, kg: 60));
    expect(bench.after.first, const CoachSet(reps: 5, kg: 70));

    expect(byName['Overhead Press']!.kind, DiffKind.unchanged);

    final raise = byName['Lateral Raise']!;
    expect(raise.kind, DiffKind.changed);
    expect(raise.setsChanged, isFalse);
    expect(raise.noteChanged, isTrue);
    expect(raise.noteBefore, 'Slow');
    expect(raise.noteAfter, isNull);

    final sled = byName['Sled Push']!;
    expect(sled.kind, DiffKind.added);
    expect(sled.custom, isTrue);
    expect(sled.before, isEmpty);

    final pushdown = byName['Tricep Pushdown']!;
    expect(pushdown.kind, DiffKind.removed);
    expect(pushdown.after, isEmpty);
    expect(pushdown.before, hasLength(2));

    expect(plan.exercises.any((e) => e.moved), isFalse);
  });

  test('a repeated exercise pairs occurrence by occurrence', () {
    final repeated = plan('rep', 'Squat day', [
      template('Squat', [(5, 100)]),
      template('Leg Curl', [(10, 40)]),
      template('Squat', [(10, 70)]),
    ]);
    final squatDay =
        diff([
          CoachPlan(
            existing: repeated,
            name: 'Squat day',
            exercises: [
              coachExercise('Squat', [(5, 100)]),
              coachExercise('Squat', [(10, 70)]),
            ],
          ),
        ]).plans.single;
    expect(squatDay.exercises.map((e) => (e.name, e.kind)), [
      ('Squat', DiffKind.unchanged),
      ('Squat', DiffKind.unchanged),
      ('Leg Curl', DiffKind.removed),
    ]);
  });

  group('a Coach edit keeps the exercise\'s guidance', () {
    final source = ExerciseTemplate(
      name: 'Squat',
      exerciseId: 'builtin:squat',
      sets: 3,
      prescription: '3 x 8-12',
      effort: 'RIR 2',
      rest: '2-3 min',
      setTargets: [
        for (var i = 0; i < 3; i++)
          SetTemplate(reps: 8, weight: 60, repsMin: 8, repsMax: 12),
      ],
    );

    test('a new load keeps prescription, effort, rest and ranges', () {
      final edited = coachExercise('Squat', [
        (8, 65),
        (8, 65),
        (8, 65),
      ]).toTemplate(effortSource: source);
      expect(edited.prescription, '3 x 8-12');
      expect(edited.effort, 'RIR 2');
      expect(edited.rest, '2-3 min');
      expect(edited.setTargets!.map((t) => (t.repsMin, t.repsMax)), [
        (8, 12),
        (8, 12),
        (8, 12),
      ]);
      expect(edited.guidanceLine, '3 × 8–12 · RPE 8 · Rest 2–3 min');
    });

    test('a changed set count drops only the written prescription', () {
      final edited = coachExercise('Squat', [
        (8, 60),
        (8, 60),
        (8, 60),
        (8, 60),
      ]).toTemplate(effortSource: source);
      expect(edited.prescription, isNull);
      expect(edited.effort, 'RIR 2');
      expect(edited.rest, '2-3 min');
      expect(edited.guidanceLine, isNot(contains('3 ×')));
    });

    test('reps outside the range drop that range and the prescription', () {
      final edited = coachExercise('Squat', [
        (5, 80),
        (8, 60),
        (8, 60),
      ]).toTemplate(effortSource: source);
      expect(edited.prescription, isNull);
      expect(edited.setTargets!.first.repsMin, isNull);
      expect(edited.setTargets![1].repsMin, 8);
      expect(edited.effort, 'RIR 2');
    });
  });
}
