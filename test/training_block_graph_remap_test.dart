// A remap (foreign import, or recovery from tombstones) gives every row a
// fresh identity. References nested inside plan and session data must follow
// the rows they name, or a repeated block's program and a today-only swap
// silently point at nothing after an import.
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_definition.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_progress.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/block_program.dart';
import 'package:gymapp/services/training_block_graph.dart';
import 'package:gymapp/services/workout_today.dart';
import 'package:gymapp/utils/training_block_identity.dart';

final _at = DateTime.utc(2026, 12, 1);

TrainingBlockGraph _graph() {
  final first = BlockProgram.buildAndDeload(4);
  final repeat = BlockProgram(
    weeks: first.weeks,
    startLoadPercent: 5,
    repeatOf: 'block-1',
  );
  final swappedOut = Exercise(
    name: 'Bench press',
    exerciseId: 'ex-bench',
    sets: [Set(reps: 8, weight: 80)],
    supersetGroup: 'a',
  );
  return TrainingBlockGraph(
    ownerId: 'owner',
    activeSplitId: 'split',
    exerciseDefinitions: const [
      ExerciseDefinition(id: 'ex-bench', name: 'Bench press', userId: 'owner'),
      ExerciseDefinition(id: 'ex-dip', name: 'Dip', userId: 'owner'),
    ],
    splits: [
      Split(id: 'split', name: 'Main', createdAt: _at)..userId = 'owner',
    ],
    plans: [
      WorkoutPlan(
        id: 'plan',
        name: 'Push',
        splitId: 'split',
        userId: 'owner',
        exercises: [
          ExerciseTemplate(
            name: 'Bench press',
            exerciseId: 'ex-bench',
            sets: 3,
            supersetGroup: 'a',
            progression: const {'model': 'double'},
            loadMode: 'weight',
          ),
        ],
        blockPrograms: {
          'block-1': first.toMap(),
          'block-2': repeat.toMap(),
          // A program for a block the graph no longer has.
          'block-gone': const BlockProgram(repeatOf: 'block-1').toMap(),
        },
      ),
    ],
    blocks: [
      for (final (i, id) in ['block-1', 'block-2'].indexed)
        TrainingBlock(
          id: id,
          splitId: 'split',
          name: 'Block ${i + 1}',
          position: i,
          createdAt: _at,
          userId: 'owner',
          plannedWeekCount: 4,
        ),
    ],
    weeks: [
      for (final block in ['block-1', 'block-2'])
        TrainingWeek(
          id: '$block-w1',
          splitId: 'split',
          blockId: block,
          number: 1,
          createdAt: _at,
          userId: 'owner',
        ),
    ],
    sessions: [
      WorkoutSession(
        id: 'session',
        date: _at,
        planName: 'Push',
        planId: 'plan',
        splitId: 'split',
        weekNumber: 1,
        trainingWeekId: 'block-2-w1',
        userId: 'owner',
        isCompleted: false,
        planExerciseIds: const ['ex-bench'],
        exercises: [
          Exercise(
            name: 'Dip',
            exerciseId: 'ex-dip',
            sets: [Set(reps: 10, weight: 0, done: true)],
            unperformed: [Set(reps: 10, weight: 0)],
            loadMode: 'bodyweight',
            adjustments: {
              TodayAdjustments.swappedFrom: WorkoutToday.snapshot(swappedOut),
              TodayAdjustments.unlinked: true,
            },
          ),
        ],
      ),
    ],
    progress: [
      WorkoutProgress(
        id: workoutProgressId('split', 'plan'),
        splitId: 'split',
        planId: 'plan',
        activeWeekId: 'block-2-w1',
        state: WorkoutProgressState.ready,
        revision: initialProgressRevision('split', 'plan'),
        userId: 'owner',
      ),
    ],
  );
}

String _blockNamed(TrainingBlockGraph g, String name) =>
    g.blocks.singleWhere((b) => b.name == name).id;

void main() {
  for (final remapExerciseIds in [true, false]) {
    group('remap (exercise ids ${remapExerciseIds ? 'copied' : 'kept'})', () {
      late TrainingBlockGraph source;
      late TrainingBlockGraph copy;

      setUp(() {
        source = _graph()..validate();
        copy = source.remap(
          ownerId: 'other',
          remapExerciseIds: remapExerciseIds,
        );
      });

      test('the copy is whole and shares no row identity', () {
        copy.validate();
        expect(copy.blocks.map((b) => b.id), isNot(contains('block-1')));
        expect(copy.blocks.map((b) => b.id), isNot(contains('block-2')));
      });

      test('block programs follow their blocks, repeatOf included', () {
        final plan = copy.plans.single;
        final block1 = _blockNamed(copy, 'Block 1');
        final block2 = _blockNamed(copy, 'Block 2');

        final programs = plan.blockPrograms!;
        expect(programs.keys, containsAll([block1, block2]));
        expect(programs.keys, isNot(contains('block-1')));
        expect(programs.keys, isNot(contains('block-2')));
        expect(programs.keys, isNot(contains('block-gone')));
        expect(programs, hasLength(3));

        final copied1 = BlockProgram.of(plan, block1);
        final copied2 = BlockProgram.of(plan, block2);
        final original = source.plans.single;
        expect(copied1.toMap(), BlockProgram.of(original, 'block-1').toMap());
        expect(copied2.repeatOf, block1);
        expect(copied2.startLoadPercent, 5);
        expect(copied2.weeks.map((w) => w.toMap()).toList(), [
          for (final w in BlockProgram.of(original, 'block-2').weeks) w.toMap(),
        ]);

        // A program for a block outside the graph stays dangling, under an
        // identity of its own, but its repeatOf still names the copied block.
        final dangling = programs.keys.toSet().difference({block1, block2});
        expect(BlockProgram.of(plan, dangling.single).repeatOf, block1);
      });

      test('the exercise a swap replaced follows the catalog', () {
        final ids = {for (final d in copy.exerciseDefinitions) d.name: d.id};
        if (remapExerciseIds) {
          expect(ids.values, isNot(contains('ex-bench')));
        } else {
          expect(ids['Bench press'], 'ex-bench');
        }
        final exercise = copy.sessions.single.exercises.single;
        expect(exercise.exerciseId, ids['Dip']);
        final swapped =
            exercise.adjustments![TodayAdjustments.swappedFrom] as Map;
        expect(swapped['exerciseId'], ids['Bench press']);
        expect(copy.sessions.single.planExerciseIds, [ids['Bench press']]);
        expect(
          copy.plans.single.exercises.single.exerciseId,
          ids['Bench press'],
        );

        // Undoing today's swap gives back the plan's exercise, by its new id.
        final restored =
            WorkoutToday.restore(copy.sessions.single).exercises.single;
        expect(restored.name, 'Bench press');
        expect(restored.exerciseId, ids['Bench press']);
        expect(restored.supersetGroup, 'a');
        expect(restored.sets.single.weight, 80);
      });

      test('the rest of the new data is carried over unchanged', () {
        final template = copy.plans.single.exercises.single;
        expect(template.supersetGroup, 'a');
        expect(template.progression, {'model': 'double'});
        expect(template.loadMode, 'weight');
        final exercise = copy.sessions.single.exercises.single;
        expect(exercise.loadMode, 'bodyweight');
        expect(exercise.sets.single.done, isTrue);
        expect(exercise.unperformed!.single.reps, 10);
        expect(exercise.adjustments![TodayAdjustments.unlinked], isTrue);
      });
    });
  }
}
