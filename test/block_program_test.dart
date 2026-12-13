import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/block_program.dart';

TrainingWeek week(String block, int n) => TrainingWeek(
  id: '$block-w$n',
  splitId: 's',
  blockId: block,
  number: n,
  createdAt: DateTime(2026),
);

TrainingBlock block(String id, int position) => TrainingBlock(
  id: id,
  splitId: 's',
  name: 'Block $id',
  position: position,
  createdAt: DateTime(2026),
);

WorkoutSession session(
  List<gym.Set> bench, {
  String? weekId,
  bool completed = false,
  DateTime? date,
}) => WorkoutSession(
  id: weekId ?? 'draft',
  date: date ?? DateTime(2026, 12, 1),
  planName: 'Push',
  planId: 'plan',
  splitId: 's',
  trainingWeekId: weekId,
  isCompleted: completed,
  exercises: [
    Exercise(
      name: 'Bench Press',
      exerciseId: 'builtin:bench-press',
      sets: bench,
    ),
  ],
);

void main() {
  final base = WorkoutPlan(
    id: 'plan',
    name: 'Push',
    splitId: 's',
    exercises: [
      ExerciseTemplate(
        name: 'Bench Press',
        exerciseId: 'builtin:bench-press',
        sets: 3,
      ),
    ],
  );
  final program = BlockProgram(
    weeks: const [
      WeekProgram(focus: 'Build'),
      WeekProgram(loadPercent: 5, rpe: 8),
      WeekProgram(focus: 'Deload', sets: 2, loadPercent: -10, rpe: 6),
    ],
  );
  final plan = BlockProgram.store(base, 'a', program);

  test('a program round-trips through the plan JSON', () {
    final restored = WorkoutPlan.fromJson(plan.toJson());
    final read = BlockProgram.of(restored, 'a');
    expect(read.weeks, hasLength(3));
    expect(read.week(3)!.isDeload, isTrue);
    expect(read.week(2)!.describe(), '+5% load · Target RPE 8');
    expect(BlockProgram.of(restored, 'other').isEmpty, isTrue);
    expect(
      BlockProgram.store(plan, 'a', BlockProgram.empty).blockPrograms,
      isNull,
    );
  });

  test('build and deload ends on a lighter week', () {
    final made = BlockProgram.buildAndDeload(4);
    expect(made.weeks.map((w) => w.loadPercent), [0, 2.5, 5, -10]);
    expect(made.week(4)!.sets, 2);
    expect(made.week(4)!.isDeload, isTrue);
  });

  test('a new week scales only pending loads, from its source week', () {
    final built = session([
      gym.Set(weight: 100, reps: 5, done: true),
      gym.Set(weight: 100, reps: 5, done: false),
      gym.Set(weight: 100, reps: 5, done: false),
    ]);
    final applied = BlockProgramApplier.apply(
      built,
      plan: plan,
      week: week('a', 2),
      source: week('a', 1),
    );
    final rows = applied.exercises.single.sets;
    expect(rows[0].weight, 100, reason: 'performed rows are never changed');
    expect(rows[1].weight, 105);
    expect(rows[2].weight, 105);
  });

  test('a deload sets the working sets and the week after restores them', () {
    final week2 = session([
      for (var i = 0; i < 3; i++) gym.Set(weight: 105, reps: 5, done: false),
    ]);
    final deload = BlockProgramApplier.apply(
      week2,
      plan: plan,
      week: week('a', 3),
      source: week('a', 2),
    );
    final rows = deload.exercises.single.sets;
    expect(rows, hasLength(2));
    // 105 / 1.05 * 0.9
    expect(rows.first.weight, 90);

    final after = BlockProgramApplier.apply(
      deload,
      plan: plan,
      week: week('a', 4),
      source: week('a', 3),
    );
    expect(after.exercises.single.sets, hasLength(3));
    expect(after.exercises.single.sets.first.weight, 100);
  });

  test('a repeated block starts heavier than the one it repeats', () {
    final repeated = BlockProgram.store(
      plan,
      'b',
      BlockProgram(weeks: program.weeks, startLoadPercent: 2.5, repeatOf: 'a'),
    );
    final fromDeload = BlockProgramApplier.apply(
      session([gym.Set(weight: 90, reps: 5, done: false)]),
      plan: repeated,
      week: week('b', 1),
      source: week('a', 3),
    );
    // 90 / 0.9 * 1.025, and the deload's two sets go back to the plan's three.
    final rows = fromDeload.exercises.single.sets;
    expect(rows, hasLength(3));
    expect(rows.map((s) => s.weight), everyElement(102.5));
  });

  test('bodyweight and assisted rows keep their values', () {
    final applied = BlockProgramApplier.apply(
      session([
        gym.Set(weight: 0, reps: 10, done: false),
        gym.Set(weight: -20, reps: 8, done: false),
      ]),
      plan: plan,
      week: week('a', 2),
      source: week('a', 1),
    );
    expect(applied.exercises.single.sets.map((s) => s.weight), [0, -20]);
  });

  test('the review compares each week with the block it repeats', () {
    final repeated = BlockProgram.store(
      plan,
      'b',
      BlockProgram(weeks: program.weeks, repeatOf: 'a'),
    );
    final blocks = [block('a', 0), block('x', 1), block('b', 2)];
    final weeksByBlock = {
      'a': [week('a', 1), week('a', 2)],
      'x': [week('x', 1)],
      'b': [week('b', 1)],
    };
    final logs = [
      session(
        [gym.Set(weight: 100, reps: 5), gym.Set(weight: 100, reps: 5)],
        weekId: 'a-w1',
        completed: true,
      ),
      session(
        [gym.Set(weight: 110, reps: 5), gym.Set(weight: 100, reps: 5)],
        weekId: 'b-w1',
        completed: true,
        date: DateTime(2026, 12, 20),
      ),
    ];
    final review = BlockReview.build(
      plan: repeated,
      block: blocks[2],
      blocks: blocks,
      weeksByBlock: weeksByBlock,
      sessions: logs,
      weekCount: 3,
    );
    expect(BlockReview.comparedWith(repeated, blocks[2], blocks)!.id, 'a');
    expect(review, hasLength(3));
    final first = review.first;
    expect(first.logged, isTrue);
    expect(first.volume, 1050);
    expect(first.equivalent!.volume, 1000);
    expect(first.volumeChange, closeTo(5, 0.001));
    expect(first.liftsBetter, (better: 1, compared: 1));
    expect(review[1].logged, isFalse);
    expect(review[2].program!.isDeload, isTrue);
  });
}
