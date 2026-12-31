import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/data/workout_presets.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/workout_plan.dart';

void main() {
  test('written prescriptions keep each set\'s range, mixed sets included', () {
    expect(prescriptionRanges('3 x 8-12'), [(8, 12), (8, 12), (8, 12)]);
    expect(prescriptionRanges('1 x 1 + 1 x 3 + 1 x 5'), [
      (1, 1),
      (3, 3),
      (5, 5),
    ]);
    expect(prescriptionRanges('1 x 1 + 4 x 4'), hasLength(5));
    expect(prescriptionRanges('AMRAP'), isEmpty);
  });

  test('installed exercises keep prescription, effort, rest and cues', () {
    final templates = [
      for (final preset in workoutPresets)
        for (final plan in preset.plans) ...presetTemplates(plan),
    ];
    final squat = templates.firstWhere((t) => t.prescription == '3 x 6-10');
    expect(squat.effort, startsWith('RIR '));
    expect(squat.rest, isNotNull);
    expect(squat.setTargets!.first.repsMin, 6);
    expect(squat.setTargets!.first.repsMax, 10);
    // The seed stays the starting value inside the range.
    expect(squat.setTargets!.first.reps, inInclusiveRange(6, 10));
    expect(squat.guidanceLine, startsWith('3 × 6–10 · RPE '));

    final mixed = templates.firstWhere(
      (t) => t.prescription == '1 x 1 + 1 x 3 + 1 x 5',
    );
    expect(mixed.setTargets!.map((t) => t.repsMax), [1, 3, 5]);
  });

  test('every preset target reads in the app\'s signs and in RPE', () {
    for (final preset in workoutPresets) {
      for (final plan in preset.plans) {
        for (final template in presetTemplates(plan)) {
          expect(
            template.guidanceLine,
            isNot(matches(RegExp(r'RIR|None|\d\s*[x-]\s*\d'))),
            reason: '${preset.id}, ${template.name}',
          );
        }
      }
    }
    String? effort(String written) =>
        ExerciseTemplate(name: 'Squat', sets: 3, effort: written).guidanceLine;
    expect(effort('RIR 1-2'), 'RPE 8–9');
    expect(effort('RIR 3 / 2-3 / 2'), 'RPE 7 / 7–8 / 8');
    // Only reps in reserve have an RPE to turn into.
    expect(effort('RPE 8'), 'RPE 8');
    expect(effort('RIR 2 on the last set'), 'RIR 2 on the last set');
  });

  test('a preset superset is paired under one group', () {
    final plan = workoutPresets
        .expand((p) => p.plans)
        .firstWhere((p) => p.exercises.any((e) => e.supersetPartner != null));
    final templates = presetTemplates(plan);
    final curl = templates.firstWhere((t) => t.name == 'Hammer Curl');
    final pushdown = templates.firstWhere((t) => t.name == 'Tricep Pushdown');
    expect(curl.supersetGroup, isNotNull);
    expect(pushdown.supersetGroup, curl.supersetGroup);
  });

  test('guidance and new fields survive plan JSON and copies', () {
    final template = presetTemplates(
      workoutPresets.first.plans.first,
    ).first.copyWith(
      progression: {'model': 'double', 'increment': 2.5},
      loadMode: 'added',
    );
    final plan = WorkoutPlan(
      name: 'P',
      exercises: [template],
      blockPrograms: {
        'b': {
          'weeks': [
            {'focus': 'Deload', 'loadPercent': -10},
          ],
        },
      },
    );
    final copy = WorkoutPlan.fromJson(plan.toJson());
    final restored = copy.exercises.single;
    expect(restored.prescription, template.prescription);
    expect(restored.progression, template.progression);
    expect(restored.loadMode, 'added');
    expect(
      restored.setTargets!.first.repsMax,
      template.setTargets!.first.repsMax,
    );
    expect(copy.blockPrograms!['b']['weeks'][0]['focus'], 'Deload');
    // Older JSON without the fields still reads.
    final legacy = ExerciseTemplate.fromJson({
      'name': 'Squat',
      'sets': 3,
      'setTargets': [
        {'reps': 5, 'weight': 100, 'rpe': null},
      ],
    });
    expect(legacy.prescription, isNull);
    expect(legacy.setTargets!.single.repsMin, isNull);
    expect(copy.copyWith(name: 'Q').blockPrograms, isNotNull);
  });
}
