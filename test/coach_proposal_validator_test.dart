import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/coach_proposal.dart';
import 'package:gymapp/services/coach/proposal_validator.dart';

import 'support/coach_fixtures.dart';

final push = plan('push', 'Push', [
  template('Bench Press', [(8, 60), (8, 60), (8, 60)], note: 'Pause rep one'),
  template('Lateral Raise', [(12, 8), (12, 8)]),
], position: 0);
final pull = plan('pull', 'Pull', [
  template('Barbell Row', [(8, 60), (8, 60)]),
], position: 1);
final legs = plan('legs', 'Legs', [
  template('Squat', [(5, 100), (5, 100), (5, 100)]),
], position: 2);

Map<String, dynamic> exercise(
  String name, {
  List<Object?>? sets,
  String? note,
  bool? custom,
}) => {
  'name': name,
  'sets':
      sets ??
      [
        {'reps': 10, 'weight': 20},
        {'reps': 10, 'weight': 20},
      ],
  'note': note,
  'custom': ?custom,
};

Map<String, dynamic> planJson(
  String? ref,
  String name, [
  List<Map<String, dynamic>>? exercises,
]) => {
  'ref': ref,
  'name': name,
  'exercises': exercises ?? [exercise('Bicep Curl')],
};

String output({
  String reply = 'Here you go.',
  String target = 'active_split',
  String? newSplitName,
  List<Object?> plans = const [],
  List<Object?> remove = const [],
}) => jsonEncode({
  'reply': reply,
  'proposal': {
    'target': target,
    'newSplitName': newSplitName,
    'plans': plans,
    'removePlanRefs': remove,
  },
});

void main() {
  const validator = ProposalValidator();
  final current = snapshot(
    [push, pull, legs],
    splitNames: ['Push Pull Legs', 'Strength'],
    customExercises: ['Landmine Press'],
  );

  ProposalValidationResult check(String raw) =>
      validator.validate(raw, current);

  ValidatedProposal valid(String raw) {
    final result = check(raw);
    expect(result.errors, isEmpty);
    return result.reply!.proposal!;
  }

  List<String> errorsOf(String raw) {
    final result = check(raw);
    expect(result.isValid, isFalse);
    return result.errors;
  }

  test('a reply without a proposal is valid, fenced or not', () {
    final raw = jsonEncode({
      'reply': '  Deload next week.  ',
      'proposal': null,
    });
    for (final written in [raw, '```json\n$raw\n```']) {
      final reply = check(written).reply!;
      expect(reply.reply, 'Deload next week.');
      expect(reply.proposal, isNull);
    }
  });

  String newSplit(
    String? name, {
    List<Object?>? plans,
    List<Object?> remove = const [],
  }) => output(
    target: 'new_split',
    newSplitName: name,
    plans: plans ?? [planJson(null, 'Upper')],
    remove: remove,
  );
  String upper(List<Map<String, dynamic>> exercises) =>
      output(plans: [planJson(null, 'Upper', exercises)]);

  for (final (name, raw, errors) in <(String, String, List<String>)>[
    ('text that is not JSON', 'Sure! Here is your plan.', ['not valid JSON']),
    ('JSON that is not an object', '[1, 2]', ['JSON object']),
    (
      'a missing reply beside a bad proposal',
      jsonEncode({'proposal': 'none'}),
      ['reply:', 'proposal:'],
    ),
    ('an unknown target', output(target: 'everything'), ['proposal.target:']),
    (
      'an unknown plan',
      output(plans: [planJson('p9', 'Arms')]),
      [
        'proposal.plans[0].ref: "p9" is not a plan ref. '
            'Valid refs: p1, p2, p3.',
      ],
    ),
    (
      'removing an unknown plan',
      output(remove: ['legs']),
      ['proposal.removePlanRefs[0]:'],
    ),
    (
      'one plan edited twice',
      output(plans: [planJson('p1', 'Push A'), planJson('p1', 'Push B')]),
      ['more than one plan'],
    ),
    (
      'a plan both edited and removed',
      output(plans: [planJson('p1', 'Push A')], remove: ['p1']),
      ['also in removePlanRefs'],
    ),
    (
      'a plan name already taken',
      output(plans: [planJson(null, 'legs')]),
      ['"legs" is already a plan name'],
    ),
    (
      'removing every plan',
      output(remove: ['p1', 'p2', 'p3']),
      ['would have 0 plans'],
    ),
    (
      'too many plans',
      output(plans: [for (var i = 0; i < 8; i++) planJson(null, 'Extra $i')]),
      ['would have 11 plans'],
    ),
    ('a proposal without changes', output(), ['changes nothing']),
    (
      'an unknown exercise, with the closest one',
      upper([exercise('Incline Dmbbell Pres')]),
      ['"Incline Dumbbell Press"'],
    ),
    (
      'an exercise twice in a plan',
      upper([exercise('Bench Press'), exercise('bench press')]),
      ['already in this plan'],
    ),
    ('a plan without exercises', upper([]), ['1 to 15 exercises, not 0']),
    (
      'sets out of bounds',
      upper([
        exercise(
          'Bench Press',
          sets: [
            {'reps': 0, 'weight': 60},
            {'reps': 8.5, 'weight': 60},
            {'reps': 8, 'weight': -5},
            // Never read as 0, which would clear the target.
            {'reps': 8},
            [8, 60],
          ],
        ),
        exercise(
          'Squat',
          sets: [
            for (var i = 0; i < 11; i++) {'reps': 5, 'weight': 100},
          ],
        ),
      ]),
      [
        'exercises[0].sets[0].reps:',
        'exercises[0].sets[1].reps:',
        'exercises[0].sets[2].weight:',
        'exercises[0].sets[3].weight:',
        'exercises[0].sets[4]:',
        'exercises[1].sets:',
      ],
    ),
    (
      'more reps than anyone does',
      upper([
        exercise(
          'Squat',
          sets: [
            {'reps': 180, 'weight': 0},
          ],
        ),
      ]),
      ['from 1 to 100'],
    ),
    (
      'a note too long to store',
      upper([exercise('Squat', note: 'x' * 201)]),
      ['at most 200 characters'],
    ),
    ('a new split without a name', newSplit(null), ['required']),
    ('a new split name in use', newSplit('strength'), ['already exists']),
    (
      'a new split name too long',
      newSplit('A very long split name indeed'),
      ['longer than 24'],
    ),
    (
      'a new split touching existing plans',
      newSplit('Upper Lower', plans: [planJson('p1', 'Upper')], remove: ['p2']),
      ['ref: must be null', 'removePlanRefs: must be empty'],
    ),
    (
      'a new split with too many plans',
      newSplit(
        'Upper Lower',
        plans: [for (var i = 0; i < 8; i++) planJson(null, 'Day $i')],
      ),
      ['1 to 7 plans, not 8'],
    ),
  ]) {
    test('refuses $name', () {
      expect(errorsOf(raw), [for (final error in errors) contains(error)]);
    });
  }

  test('a new split is refused at the split limit', () {
    final result = validator.validate(
      newSplit('F'),
      snapshot([push], splitNames: ['A', 'B', 'C', 'D', 'E']),
    );
    expect(result.errors, [contains('already has 5 splits')]);
    // Steering the retry to active_split made it rewrite the whole split.
    expect(result.errors.single, contains('"proposal": null'));
  });

  test(
    'a ref replaces that plan, no ref adds one, and refs can be removed',
    () {
      final proposal = valid(
        output(
          plans: [
            planJson('p2', 'Pull day', [
              exercise('pull-ups'),
              exercise('  barbell   row ', note: '  Slow eccentric  '),
            ]),
            // The name of a removed plan is free again.
            planJson(null, 'Legs'),
          ],
          remove: ['p3'],
        ),
      );
      expect(proposal.target, CoachTarget.activeSplit);
      final [edited, added] = proposal.plans;
      expect(edited.existing, same(pull));
      expect(edited.name, 'Pull day');
      expect(edited.exercises.map((e) => (e.name, e.custom, e.note)), [
        ('Pull-ups', false, null),
        ('Barbell Row', false, 'Slow eccentric'),
      ]);
      expect(added.isNew, isTrue);
      expect(proposal.removedPlans, [legs]);
    },
  );

  test('a new split gets its name and may reuse plan names', () {
    final proposal = valid(
      newSplit(' Upper Lower ', plans: [planJson(null, 'Push')]),
    );
    expect(proposal.target, CoachTarget.newSplit);
    expect(proposal.newSplitName, 'Upper Lower');
    expect(proposal.plans.single.isNew, isTrue);
    expect(proposal.removedPlans, isEmpty);
  });

  test('exercise names resolve to the library or the names in use', () {
    final proposal = valid(
      upper([
        exercise('Incline DB Press'),
        exercise('landmine press'),
        exercise('Sled Push', custom: true),
        exercise('Bench Press', custom: true),
      ]),
    );
    expect(proposal.plans.single.exercises.map((e) => (e.name, e.custom)), [
      ('Incline Dumbbell Press', false),
      ('Landmine Press', true),
      ('Sled Push', true),
      ('Bench Press', false),
    ]);
  });

  test('weights round to a quarter kilo', () {
    final proposal = valid(
      upper([
        exercise(
          'Bench Press',
          sets: [
            {'reps': 8, 'weight': 61.3},
            {'reps': 8.0, 'weight': 0},
          ],
        ),
      ]),
    );
    expect(proposal.plans.single.exercises.single.sets, const [
      CoachSet(reps: 8, kg: 61.25),
      CoachSet(reps: 8, kg: 0),
    ]);
  });

  group('units', () {
    final pounds = snapshot([
      // 135 lbs, as the app stores what was typed.
      plan('push', 'Push', [
        template('Bench Press', [(5, 61.23496995)]),
        template('Overhead Press', [(5, 45)]),
      ]),
    ], weightUnit: 'lbs');

    CoachExercise read(String name, num weight) {
      final result = validator.validate(
        output(
          plans: [
            planJson('p1', 'Push', [
              exercise(
                name,
                sets: [
                  {'reps': 6, 'weight': weight},
                ],
              ),
            ]),
          ],
        ),
        pounds,
      );
      expect(result.errors, isEmpty);
      return result.reply!.proposal!.plans.single.exercises.single;
    }

    test('a weight the model copied is the stored weight, to the gram', () {
      expect(read('Bench Press', 135).sets.single.kg, 61.23496995);
      // 45 kg reads 99.25 lbs in the context.
      expect(read('Overhead Press', 99.25).sets.single.kg, 45);
    });

    test('a new weight is read in the unit the user lifts in', () {
      expect(read('Bench Press', 140).sets.single.kg, closeTo(63.503, 0.001));
    });

    test('the limits are in that unit too', () {
      final result = validator.validate(
        output(
          plans: [
            planJson('p1', 'Push', [
              exercise(
                'Bench Press',
                sets: [
                  {'reps': 5, 'weight': 1200},
                ],
              ),
            ]),
          ],
        ),
        pounds,
      );
      expect(result.errors.single, contains('from 0 to 1102'));
    });
  });

  group('how an exercise is done', () {
    CoachExercise read(Map<String, dynamic> fields) =>
        valid(
          output(
            plans: [
              planJson(null, 'Upper', [
                {
                  ...exercise(
                    'Bench Press',
                    sets: [
                      {'reps': 10, 'weight': 60},
                      {'reps': 10, 'weight': 60},
                    ],
                  ),
                  ...fields,
                },
              ]),
            ],
          ),
        ).plans.single.exercises.single;

    test('range, effort, rest and progression are read', () {
      final guidance =
          read({
            'repRange': '8-12',
            'rpe': 8,
            'rest': '2-3 min',
            'progression': 'double',
          }).guidance;
      expect(
        guidance.label(),
        '8–12 reps · RPE 8 · Rest 2-3 min · Double progression',
      );
    });

    test('a range only some sets fit is dropped, not the sets', () {
      final mixed = read({
        'repRange': '8-12',
        'rest': '3 min',
        'sets': [
          {'reps': 5, 'weight': 80},
          {'reps': 10, 'weight': 60},
        ],
      });
      expect(mixed.sets.map((set) => set.reps), [5, 10]);
      expect(mixed.guidance.repsMin, isNull);
      expect(mixed.guidance.rest, '3 min');
    });

    test('what cannot be read is left out rather than sent back', () {
      final guidance =
          read({
            'repRange': 'lots',
            'rpe': 14,
            'progression': 'magic',
            'superset': 'AB',
          }).guidance;
      expect(guidance, CoachGuidance.unset);
    });
  });

  test('a hold counts seconds, well past the rep limit', () {
    final hold =
        valid(
          upper([
            exercise(
              'Plank',
              sets: [
                {'reps': 180, 'weight': 0},
              ],
            ),
          ]),
        ).plans.single.exercises.single;
    expect(hold.sets.single.reps, 180);
  });

  test('help from a machine is a negative weight, however it is signed', () {
    final assisted = snapshot([
      plan('pull', 'Pull', [
        template('Pull-ups', [(8, -20)]),
      ]),
    ]);
    for (final weight in [-15, 15]) {
      final result = validator.validate(
        output(
          plans: [
            planJson('p1', 'Pull', [
              exercise(
                'Pull-ups',
                sets: [
                  {'reps': 8, 'weight': weight},
                ],
              ),
            ]),
          ],
        ),
        assisted,
      );
      expect(result.errors, isEmpty);
      expect(
        result.reply!.proposal!.plans.single.exercises.single.sets.single.kg,
        -15,
      );
    }
  });

  group('lookups', () {
    String asking(Object? lookups, {Object? proposal, String reply = ''}) =>
        jsonEncode({'lookups': lookups, 'reply': reply, 'proposal': proposal});

    test('a request to look something up needs no reply', () {
      final reply =
          check(
            asking([
              {'type': 'exercise_history', 'exercise': ' Squat '},
              {'type': 'workouts', 'from': '2026-08-31', 'to': '2026-08-01'},
              {'type': 'records'},
              {'type': 'exercise_history'},
              {'type': 'secrets'},
            ]),
          ).reply!;
      expect(
        [for (final lookup in reply.lookups) lookup.kind],
        [
          CoachLookupKind.exerciseHistory,
          CoachLookupKind.workouts,
          CoachLookupKind.records,
        ],
      );
      expect(reply.lookups.first.exercise, 'Squat');
      // A range written backwards is still that range.
      expect(reply.lookups[1].from, DateTime(2026, 8, 1));
      expect(reply.lookups[1].to, DateTime(2026, 8, 31));
    });

    test('an answer with a plan in it is an answer', () {
      final result = check(
        asking(
          [
            {'type': 'records'},
          ],
          reply: 'Done.',
          proposal: {
            'target': 'active_split',
            'newSplitName': null,
            'plans': [planJson(null, 'Arms')],
            'removePlanRefs': <String>[],
          },
        ),
      );
      expect(result.reply!.lookups, isEmpty);
      expect(result.reply!.proposal, isNotNull);
    });
  });

  group('extras beside the answer', () {
    CoachReply extras(Map<String, Object?> fields) =>
        check(
          jsonEncode({'reply': 'Fine.', 'proposal': null, ...fields}),
        ).reply!;

    test('a broken extra never costs the answer', () {
      final reply = extras({
        'charts': 'none',
        'remember': [1, null],
        'followUps': {'a': 'b'},
      });
      expect(reply.reply, 'Fine.');
      expect(reply.charts, isEmpty);
      expect(reply.remember, isEmpty);
      expect(reply.followUps, isEmpty);
    });
  });
}
