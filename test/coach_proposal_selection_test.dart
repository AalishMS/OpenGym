import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/coach_proposal.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/services/coach/proposal_diff.dart';
import 'package:gymapp/services/coach/proposal_selection.dart';

import 'support/coach_fixtures.dart';

CoachExercise coachExercise(String name, List<(int, double)> sets) =>
    CoachExercise(
      name: name,
      sets: [for (final (reps, kg) in sets) CoachSet(reps: reps, kg: kg)],
    );

List<CoachExercise> echo(WorkoutPlan plan) => [
  for (final exercise in plan.exercises)
    CoachExercise(
      name: exercise.name,
      sets: coachSetsOf(exercise),
      note: coachNote(exercise.note),
    ),
];

ProposalSelection select(
  List<CoachPlan> plans, {
  required List<WorkoutPlan> snapshotPlans,
  List<WorkoutPlan> removed = const [],
}) => ProposalSelection(
  ProposalDiff.compute(
    ValidatedProposal(
      target: CoachTarget.activeSplit,
      newSplitName: null,
      plans: plans,
      removedPlans: removed,
      snapshot: snapshot(snapshotPlans),
    ),
  ),
);

/// The change touching [name] in the plan called [planName].
ReviewChange change(
  ProposalSelection selection,
  String planName, [
  String? name,
  ReviewChangeKind kind = ReviewChangeKind.exercise,
]) => selection.changes.firstWhere(
  (change) =>
      change.plan.name == planName &&
      change.kind == kind &&
      (name == null || change.exercise?.name == name),
);

List<String> names(CoachPlan plan) => [
  for (final exercise in plan.exercises) exercise.name,
];

void main() {
  final push = plan('push', 'Push', [
    template('Bench Press', [(8, 60), (8, 60), (8, 60)]),
    template('Overhead Press', [(8, 40), (8, 40)]),
    template('Lateral Raise', [(12, 8), (12, 8)], note: 'Slow'),
    template('Tricep Pushdown', [(12, 25), (12, 25)]),
  ], position: 0);
  final legs = plan('legs', 'Legs', [
    template('Squat', [(5, 100)]),
  ], position: 1);

  /// Renames Push, adds one exercise, changes one, removes two, adds an Arms
  /// plan, and removes Legs.
  ProposalSelection mixed() => select(
    [
      CoachPlan(
        existing: push,
        name: 'Push A',
        exercises: [
          coachExercise('Incline Dumbbell Press', [(10, 22.5), (10, 22.5)]),
          coachExercise('Overhead Press', [(8, 40), (8, 40), (8, 40)]),
          echo(push)[2],
        ],
      ),
      CoachPlan(
        existing: null,
        name: 'Arms',
        exercises: [
          coachExercise('Barbell Curl', [(10, 30)]),
          coachExercise('Skull Crusher', [(10, 25)]),
        ],
      ),
    ],
    snapshotPlans: [push, legs],
    removed: [legs],
  );

  test('everything starts kept, and resolves to the whole proposal', () {
    final selection = mixed();
    expect(selection.changes, hasLength(8));
    expect(selection.keepsAll, isTrue);
    expect(selection.problems, isEmpty);
    final resolved = selection.resolve();
    expect(resolved.plans.map((plan) => plan.name), ['Push A', 'Arms']);
    expect(resolved.removedPlans, [legs]);
    expect(names(resolved.plans.first), [
      'Incline Dumbbell Press',
      'Overhead Press',
      'Lateral Raise',
    ]);
  });

  test('a skipped change keeps the stored exercise exactly', () {
    final legacy = plan('legacy', 'Pull', [
      ExerciseTemplate(name: 'Face Pull', sets: 2, note: '  High elbows '),
      template('Barbell Row', [(10, 50)]),
    ]);
    final selection = select(
      [
        CoachPlan(
          existing: legacy,
          name: 'Pull',
          exercises: [
            echo(legacy).first,
            coachExercise('Barbell Row', [(8, 55)]),
          ],
        ),
      ],
      snapshotPlans: [legacy],
    );
    expect(selection.changes, hasLength(1));
    selection.setKept(change(selection, 'Pull', 'Barbell Row'), false);

    // Nothing kept in the plan, so it isn't written at all.
    expect(selection.resolve().plans, isEmpty);

    // Kept, the unchanged exercise is still copied as stored: no padded
    // targets, note untrimmed.
    selection.setAllKept(true);
    final templates = [
      for (final exercise in selection.resolve().plans.single.exercises)
        exercise.toTemplate(),
    ];
    expect(templates.first.setTargets, isNull);
    expect(templates.first.note, '  High elbows ');
    expect(templates.last.setTargets!.single.weight, 55);
  });

  test('skipped changes to a plan leave what they touched as stored', () {
    final selection = mixed();
    for (final (name, kind) in [
      (null, ReviewChangeKind.rename),
      // Removals go back where they were.
      ('Bench Press', ReviewChangeKind.exercise),
      ('Tricep Pushdown', ReviewChangeKind.exercise),
      ('Overhead Press', ReviewChangeKind.exercise),
    ]) {
      selection.setKept(change(selection, 'Push A', name, kind), false);
    }
    final written = selection.resolve().plans.first;
    expect(written.name, 'Push');
    expect(written.existing, push);
    expect(names(written), [
      'Bench Press',
      'Incline Dumbbell Press',
      'Overhead Press',
      'Lateral Raise',
      'Tricep Pushdown',
    ]);
    final press = written.exercises[2].toTemplate();
    expect(press.sets, 2);
    expect(press.setTargets!.first.weight, 40);
  });

  test('skipped additions are left out, and a skipped plan removal keeps the '
      'plan', () {
    final selection = mixed();
    for (final (plan, name, kind) in [
      ('Push A', 'Incline Dumbbell Press', ReviewChangeKind.exercise),
      ('Arms', 'Skull Crusher', ReviewChangeKind.exercise),
      ('Legs', null, ReviewChangeKind.removePlan),
    ]) {
      selection.setKept(change(selection, plan, name, kind), false);
    }
    final resolved = selection.resolve();
    expect(names(resolved.plans.first), ['Overhead Press', 'Lateral Raise']);
    expect(names(resolved.plans.last), ['Barbell Curl']);
    expect(resolved.removedPlans, isEmpty);

    selection.setPlanKept(selection.plans.elementAt(1), false);
    expect(selection.resolve().plans.map((plan) => plan.name), ['Push A']);
  });

  test('a skipped reorder keeps the stored order, and an addition follows its '
      'neighbour', () {
    final day = plan('day', 'Full body', [
      template('Squat', [(5, 100)]),
      template('Bench Press', [(5, 80)]),
      template('Barbell Row', [(8, 60)]),
    ]);
    // Row moves to the top and a curl follows it.
    final selection = select(
      [
        CoachPlan(
          existing: day,
          name: 'Full body',
          exercises: [
            echo(day)[2],
            coachExercise('Barbell Curl', [(10, 30)]),
            echo(day)[0],
            echo(day)[1],
          ],
        ),
      ],
      snapshotPlans: [day],
    );
    expect(names(selection.resolve().plans.single), [
      'Barbell Row',
      'Barbell Curl',
      'Squat',
      'Bench Press',
    ]);
    selection.setKept(
      change(selection, 'Full body', null, ReviewChangeKind.reorder),
      false,
    );
    expect(names(selection.resolve().plans.single), [
      'Squat',
      'Bench Press',
      'Barbell Row',
      'Barbell Curl',
    ]);
  });

  final arms = CoachPlan(
    existing: null,
    name: 'Arms',
    exercises: [
      coachExercise('Barbell Curl', [(10, 30)]),
    ],
  );

  group('problems', () {
    test('a plan left with no exercises', () {
      final solo = plan('solo', 'Push', [
        template('Bench Press', [(8, 60)]),
      ]);
      final selection = select(
        [
          CoachPlan(
            existing: solo,
            name: 'Push',
            exercises: [
              coachExercise('Push-up', [(15, 0)]),
            ],
          ),
        ],
        snapshotPlans: [solo],
      );
      selection.setKept(change(selection, 'Push', 'Push-up'), false);
      expect(selection.problems, [
        'Push would have no exercises. Keep at least one.',
      ]);
    });

    test('a split left with no plans', () {
      final selection = select([arms], snapshotPlans: [legs], removed: [legs]);
      selection.setKept(change(selection, 'Arms', 'Barbell Curl'), false);
      expect(selection.problems, [
        'The split would have no plans. Keep at least one.',
      ]);
    });

    test('a split over the plan limit', () {
      final full = [
        for (var index = 0; index < 10; index++)
          plan('p$index', 'Day $index', [
            template('Squat', [(5, 100)]),
          ]),
      ];
      final selection = select(
        [arms],
        snapshotPlans: full,
        removed: [full.first],
      );
      expect(selection.problems, isEmpty);
      selection.setKept(
        change(selection, 'Day 0', null, ReviewChangeKind.removePlan),
        false,
      );
      expect(selection.problems.single, startsWith('The split would have 11'));
    });

    test('two plans with one name', () {
      final pull = plan('pull', 'Pull', [
        template('Barbell Row', [(10, 50)]),
      ]);
      final selection = select(
        [
          CoachPlan(existing: pull, name: 'Back', exercises: echo(pull)),
          CoachPlan(
            existing: null,
            name: 'Pull',
            exercises: [
              coachExercise('Pull-up', [(8, 0)]),
            ],
          ),
        ],
        snapshotPlans: [pull],
      );
      expect(selection.problems, isEmpty);
      selection.setKept(
        change(selection, 'Back', null, ReviewChangeKind.rename),
        false,
      );
      expect(selection.problems, [
        'Two plans would be named Pull. Keep or skip both.',
      ]);
    });
  });
}
