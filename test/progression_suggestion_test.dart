import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_progress.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/navigation/workout_destination.dart';
import 'package:gymapp/providers/workout_controller.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/services/block_program.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/load_progression.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';

/// What a plan's progression suggestion compares against (the workout
/// today's rows were built from, matched listing by listing), and what
/// Previous shows beside those rows.
void main() {
  final harness = HiveTestHarness();
  final created = DateTime(2026);

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });
  setUp(() async {
    await harness.open(includeSplits: true);
    await HiveService.putSplitRaw(
      Split(id: 's', name: 'Training', createdAt: created),
    );
  });
  tearDown(() => harness.close());

  ExerciseTemplate squat(String model, double kg) => ExerciseTemplate(
    name: 'Squat',
    exerciseId: 'builtin:squat',
    sets: 3,
    progression: ProgressionRule(model: ProgressionModel.parse(model)).toMap(),
    setTargets: [for (var i = 0; i < 3; i++) SetTemplate(reps: 5, weight: kg)],
  );

  Exercise logged(List<(double, int)> sets) => Exercise(
    name: 'Squat',
    exerciseId: 'builtin:squat',
    sets: [
      for (final (kg, reps) in sets)
        gym.Set(weight: kg, reps: reps, done: true),
    ],
  );

  /// Blocks `b1`… with [weeks] weeks each, the plan, its logs and progress
  /// on [active].
  Future<void> seed({
    required WorkoutPlan plan,
    required Map<String, int> weeks,
    required List<WorkoutSession> sessions,
    required String active,
  }) async {
    var position = 0;
    final ids = <String>[];
    for (final MapEntry(key: block, value: count) in weeks.entries) {
      await HiveService.putTrainingBlockRaw(
        TrainingBlock(
          id: block,
          splitId: 's',
          name: block,
          position: position++,
          createdAt: created,
        ),
      );
      for (var n = 1; n <= count; n++) {
        await HiveService.putTrainingWeekRaw(
          TrainingWeek(
            id: '$block-w$n',
            splitId: 's',
            blockId: block,
            number: n,
            createdAt: created,
          ),
        );
        ids.add('$block-w$n');
      }
    }
    await HiveService.putPlanRaw(plan);
    for (final s in sessions) {
      await HiveService.putSessionRaw(s);
    }
    await HiveService.putWorkoutProgressRaw(
      WorkoutProgress(
        id: 'progress',
        splitId: 's',
        planId: plan.id!,
        activeWeekId: active,
        state: WorkoutProgressState.ready,
        revision: 'r1',
        availableWeekIds: ids,
      ),
    );
  }

  WorkoutSession log(
    String id,
    String weekId,
    int day,
    List<Exercise> exercises, {
    bool completed = true,
  }) => WorkoutSession(
    id: id,
    planId: 'p',
    planName: 'Legs',
    splitId: 's',
    trainingWeekId: weekId,
    date: DateTime(2026, 11, day),
    isCompleted: completed,
    exercises: exercises,
  );

  WorkoutController open(String weekId) {
    final sessions = WorkoutSessionProvider();
    addTearDown(sessions.dispose);
    final controller = WorkoutController(
      plan: HiveService.getPlanById('p')!,
      destination: WorkoutDestination.week('p', weekId),
      weightUnit: () => 'kg',
      sessions: () => sessions,
      showMessage: (_) {},
      confirmPauseOther: (_) async => false,
    );
    addTearDown(controller.dispose);
    expect(controller.currentWeek, weekId);
    return controller;
  }

  test('a new block never builds on the deload week before it', () async {
    final program = BlockProgram.buildAndDeload(4, deloadSets: 2);
    var plan = WorkoutPlan(
      id: 'p',
      name: 'Legs',
      splitId: 's',
      exercises: [squat('topset', 100)],
    );
    plan = BlockProgram.store(plan, 'b1', program);
    plan = BlockProgram.store(
      plan,
      'b2',
      BlockProgram(weeks: program.weeks, startLoadPercent: 5, repeatOf: 'b1'),
    );
    await seed(
      plan: plan,
      weeks: {'b1': 4, 'b2': 1},
      active: 'b2-w1',
      sessions: [
        log('w1', 'b1-w1', 1, [
          logged([(100, 5), (100, 5), (100, 5)]),
        ]),
        log('w2', 'b1-w2', 8, [
          logged([(102.5, 5), (102.5, 5), (102.5, 5)]),
        ]),
        log('w3', 'b1-w3', 15, [
          logged([(105, 5), (105, 5), (105, 5)]),
        ]),
        log('w4', 'b1-w4', 22, [
          logged([(90, 5), (90, 5)]),
        ]),
      ],
    );
    final controller = open('b2-w1');
    final session = controller.currentSession();
    expect(
      session.exercises.single.sets.map((s) => s.weight),
      everyElement(105),
      reason: 'Week 1 is built from the first block\'s Week 1, 5% heavier',
    );
    expect(controller.dayFor(session, 0, unit: 'kg').suggestion, isNull);
    expect(controller.previousFor('builtin:squat').map((s) => s.weight), [
      100,
      100,
      100,
    ], reason: 'Previous is the Week 1 being repeated, not the deload');
  });

  group('Previous across blocks', () {
    Exercise row(double kg) => logged([(kg, 5), (kg, 5), (kg, 5)]);
    Exercise curl(double kg) => Exercise(
      name: 'Leg Curl',
      exerciseId: 'builtin:leg-curl',
      sets: [gym.Set(weight: kg, reps: 10, done: true)],
    );
    WorkoutPlan legs({BlockProgram? b3}) {
      final plan = WorkoutPlan(
        id: 'p',
        name: 'Legs',
        splitId: 's',
        exercises: [squat('manual', 100)],
      );
      return b3 == null ? plan : BlockProgram.store(plan, 'b3', b3);
    }

    double? previous(WorkoutController c, [String id = 'builtin:squat']) =>
        c.previousFor(id).firstOrNull?.weight;

    test('Week 1 reads the last block\'s Week 1, and what that lacks from '
        'its latest log', () async {
      await seed(
        plan: legs(),
        weeks: {'b1': 3, 'b2': 1},
        active: 'b2-w1',
        sessions: [
          log('w1', 'b1-w1', 1, [row(100)]),
          log('w2', 'b1-w2', 8, [row(105), curl(12)]),
          log('w3', 'b1-w3', 15, [row(110), curl(14)]),
        ],
      );
      final controller = open('b2-w1');
      expect(previous(controller), 100);
      expect(
        controller.currentSession().exercises.first.sets.first.weight,
        100,
        reason: 'the rows and Previous agree',
      );
      expect(previous(controller, 'builtin:leg-curl'), 14);
    });

    test('Week 1 falls back to the latest log when the last block skipped '
        'its own', () async {
      await seed(
        plan: legs(),
        weeks: {'b1': 3, 'b2': 1},
        active: 'b2-w1',
        sessions: [
          log('w2', 'b1-w2', 8, [row(105)]),
          log('w3', 'b1-w3', 15, [row(110)]),
        ],
      );
      expect(previous(open('b2-w1')), 110);
    });

    test('later weeks read the week before, not the last block\'s same '
        'week', () async {
      await seed(
        plan: legs(),
        weeks: {'b1': 2, 'b2': 2},
        active: 'b2-w2',
        sessions: [
          log('w1', 'b1-w1', 1, [row(100)]),
          log('w2', 'b1-w2', 8, [row(110)]),
          log('w3', 'b2-w1', 15, [row(102.5)]),
        ],
      );
      expect(previous(open('b2-w2')), 102.5);
    });

    test('Week 1 of a repeated block reads the block it repeats', () async {
      await seed(
        plan: legs(b3: const BlockProgram(repeatOf: 'b1')),
        weeks: {'b1': 2, 'b2': 1, 'b3': 1},
        active: 'b3-w1',
        sessions: [
          log('w1', 'b1-w1', 1, [row(100)]),
          log('w2', 'b1-w2', 8, [row(110)]),
          log('w3', 'b2-w1', 15, [row(80)]),
        ],
      );
      expect(previous(open('b3-w1')), 100);
    });

    test('a repeated Week 1 still reads its own first log', () async {
      await seed(
        plan: legs(),
        weeks: {'b1': 1, 'b2': 1},
        active: 'b2-w1',
        sessions: [
          log('w1', 'b1-w1', 1, [row(100)]),
          log('w2', 'b2-w1', 8, [row(105)]),
          log('again', 'b2-w1', 9, completed: false, [row(105)]),
        ],
      );
      final controller = open('b2-w1');
      expect(controller.currentSession().id, 'again');
      expect(previous(controller), 105);
    });
  });

  test('a listed-twice lift compares with its own listing', () async {
    await seed(
      plan: WorkoutPlan(
        id: 'p',
        name: 'Legs',
        splitId: 's',
        exercises: [squat('linear', 100), squat('linear', 60)],
      ),
      weeks: {'b1': 2},
      active: 'b1-w2',
      sessions: [
        log('w1', 'b1-w1', 1, [
          logged([(100, 5), (100, 5), (100, 5)]),
          logged([(60, 5), (60, 5), (60, 5)]),
        ]),
      ],
    );
    final controller = open('b1-w2');
    final session = controller.currentSession();
    final heavy = controller.dayFor(session, 0, unit: 'kg').suggestion!;
    final light = controller.dayFor(session, 1, unit: 'kg').suggestion!;
    expect(heavy.targets.map((s) => s.weight), everyElement(102.5));
    expect(light.targets.map((s) => s.weight), everyElement(62.5));
  });

  test('a repeated week compares with its own first log', () async {
    await seed(
      plan: WorkoutPlan(
        id: 'p',
        name: 'Legs',
        splitId: 's',
        exercises: [squat('linear', 100)],
      ),
      weeks: {'b1': 2},
      active: 'b1-w2',
      sessions: [
        log('w1', 'b1-w1', 1, [
          logged([(100, 5), (100, 5), (100, 5)]),
        ]),
        log('w2', 'b1-w2', 8, [
          logged([(102.5, 5), (102.5, 5), (102.5, 5)]),
        ]),
        // Repeat week: a second workout in the same slot, not started.
        log('again', 'b1-w2', 9, completed: false, [
          Exercise(
            name: 'Squat',
            exerciseId: 'builtin:squat',
            sets: [
              for (var i = 0; i < 3; i++)
                gym.Set(weight: 102.5, reps: 5, done: false),
            ],
          ),
        ]),
      ],
    );
    final controller = open('b1-w2');
    final session = controller.currentSession();
    expect(session.id, 'again');
    expect(controller.previousFor('builtin:squat').first.weight, 102.5);
    final suggestion = controller.dayFor(session, 0, unit: 'kg').suggestion;
    expect(suggestion?.targets.map((s) => s.weight), everyElement(105));
  });
}
