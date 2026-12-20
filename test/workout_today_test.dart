import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/load_mode.dart';
import 'package:gymapp/services/load_progression.dart';
import 'package:gymapp/services/workout_session_edits.dart';
import 'package:gymapp/services/workout_session_initializer.dart';
import 'package:gymapp/services/workout_today.dart';

gym.Set pending(double weight, int reps) =>
    gym.Set(weight: weight, reps: reps, done: false);
gym.Set done(double weight, int reps) =>
    gym.Set(weight: weight, reps: reps, done: true);

WorkoutSession draft(List<Exercise> exercises, {bool completed = false}) =>
    WorkoutSession(
      id: 'd',
      date: DateTime(2026, 12, 1),
      planName: 'Push',
      planId: 'plan',
      splitId: 'split',
      exercises: exercises,
      isCompleted: completed,
    );

void main() {
  final week2 = TrainingWeek(
    id: 'w2',
    splitId: 'split',
    blockId: 'b',
    number: 2,
    createdAt: DateTime(2026),
  );
  final plan = WorkoutPlan(
    id: 'plan',
    name: 'Push',
    splitId: 'split',
    exercises: [
      ExerciseTemplate(
        name: 'Bench Press',
        exerciseId: 'builtin:bench-press',
        sets: 3,
      ),
      ExerciseTemplate(
        name: 'Overhead Press',
        exerciseId: 'builtin:overhead-press',
        sets: 2,
      ),
    ],
  );

  group('performed and pending rows', () {
    test('legacy sets without a state count as performed', () {
      final set = gym.Set(weight: 60, reps: 5);
      expect(set.performed, isTrue);
      expect(set.toJson().containsKey('done'), isFalse);
      expect(gym.Set.fromJson(set.toJson()).done, isNull);
      expect(gym.Set.fromJson(pending(1, 2).toJson()).done, isFalse);
    });

    test('finish logs only performed rows unless the rest are confirmed', () {
      final session = draft([
        Exercise(
          name: 'Bench Press',
          exerciseId: 'builtin:bench-press',
          sets: [done(80, 5), pending(80, 5), pending(0, 0)],
        ),
      ]);
      expect(WorkoutToday.finishCounts(session).performed, 1);
      expect(WorkoutToday.finishCounts(session).populatedPending, 1);

      final only = WorkoutToday.finalize(session, confirmRemaining: false);
      expect(only.exercises.single.sets, hasLength(1));
      expect(only.exercises.single.unperformed, hasLength(2));

      final all = WorkoutToday.finalize(session, confirmRemaining: true);
      expect(all.exercises.single.sets, hasLength(2));
      expect(all.exercises.single.sets.every((s) => s.performed), isTrue);
      // The empty row is never logged.
      expect(all.exercises.single.unperformed, hasLength(1));
    });

    test('a set marked done marks the waiting sets before it, and taking it '
        'back is that set alone', () {
      final session = draft([
        Exercise(
          name: 'Bench Press',
          sets: [
            pending(60, 8),
            gym.Set(weight: 0, reps: 0, done: false),
            pending(60, 8),
            pending(60, 6),
            pending(60, 8),
          ],
        ),
        Exercise(name: 'Overhead Press', sets: [pending(40, 8)]),
      ]);
      List<bool?> states(WorkoutSession s, int i) => [
        for (final set in s.exercises[i].sets) set.done,
      ];
      final third = WorkoutSessionEdits.withSetDone(session, 0, 3, true);
      // A row with nothing entered can't have been done; the row after it
      // and the other exercise are not touched.
      expect(states(third, 0), [true, false, true, true, false]);
      expect(states(third, 1), [false]);
      expect(third.exercises.first.sets[3].reps, 6);
      final back = WorkoutSessionEdits.withSetDone(third, 0, 3, false);
      expect(states(back, 0), [true, false, true, false, false]);
    });

    test('a skipped exercise logs nothing and keeps its rows', () {
      final session = WorkoutSessionEdits.withSkipped(
        draft([
          Exercise(name: 'Bench Press', sets: [pending(80, 5), pending(80, 5)]),
        ]),
        0,
        true,
      );
      expect(WorkoutToday.finishCounts(session).performed, 0);
      final logged = WorkoutToday.finalize(session, confirmRemaining: true);
      expect(logged.exercises.single.sets, isEmpty);
      expect(logged.exercises.single.unperformed, hasLength(2));
    });

    test('pending rows are never live records', () {
      final view = WorkoutToday.performedView(
        draft([
          Exercise(name: 'Bench Press', sets: [done(80, 5), pending(200, 5)]),
        ]),
      );
      expect(view.exercises.single.sets[1].reps, 0);
      expect(view.exercises.single.sets[0].weight, 80);
    });

    test('the next week keeps the intended set count after an omission', () {
      final logged =
          WorkoutToday.finalize(
            draft([
              Exercise(
                name: 'Bench Press',
                exerciseId: 'builtin:bench-press',
                sets: [done(80, 5), pending(80, 5), pending(80, 5)],
              ),
              Exercise(
                name: 'Overhead Press',
                exerciseId: 'builtin:overhead-press',
                sets: [done(40, 8), done(40, 8)],
              ),
            ]),
            confirmRemaining: false,
          ).copyWith(
            isCompleted: true,
            planExerciseIds: plan.exercises.map((e) => e.exerciseId!).toList(),
          );
      final next = WorkoutSessionInitializer.initialize(
        plan: plan,
        week: week2,
        previousSession: logged,
        lastSession: logged,
      );
      final bench = next.exercises.first;
      expect(bench.sets, hasLength(3));
      expect(bench.sets.every((s) => s.done == false), isTrue);
      expect(bench.sets.map((s) => s.weight), [80, 80, 80]);
    });
  });

  group('today only', () {
    final base = draft([
      Exercise(
        name: 'Bench Press',
        exerciseId: 'builtin:bench-press',
        sets: [pending(80, 5)],
      ),
      Exercise(
        name: 'Overhead Press',
        exerciseId: 'builtin:overhead-press',
        sets: [pending(40, 8)],
      ),
      Exercise(
        name: 'Lateral Raise',
        exerciseId: 'builtin:lateral-raise',
        sets: [pending(10, 12)],
      ),
    ]);

    test('several deferrals restore the original order', () {
      final first = WorkoutSessionEdits.deferToEnd(base, 0);
      final second = WorkoutSessionEdits.deferToEnd(first, 1);
      expect(
        WorkoutToday.restore(second).exercises.map((e) => e.name),
        base.exercises.map((e) => e.name),
      );
    });

    test('omitting a middle set preserves the order of mixed loads', () {
      final logged = WorkoutToday.finalize(
        draft([
          Exercise(
            name: 'Row',
            sets: [done(80, 3), pending(70, 5), done(60, 8)],
          ),
        ]),
        confirmRemaining: false,
      );
      expect(logged.exercises.single.sets.map((s) => s.weight), [80, 60]);
      expect(
        WorkoutToday.restore(logged).exercises.single.sets.map((s) => s.weight),
        [80, 70, 60],
      );
    });

    test('do later moves to the end and restores its place', () {
      final moved = WorkoutSessionEdits.deferToEnd(base, 0);
      expect(moved.exercises.last.name, 'Bench Press');
      expect(WorkoutToday.isDeferred(moved.exercises.last), isTrue);
      final restored = WorkoutToday.restore(moved);
      expect(restored.exercises.map((e) => e.name), [
        'Bench Press',
        'Overhead Press',
        'Lateral Raise',
      ]);
      expect(restored.exercises.every((e) => e.adjustments == null), isTrue);
    });

    test('a swap for today gives the original back next time', () {
      final swapped = WorkoutSessionEdits.swapForToday(
        base,
        1,
        name: 'Arnold Press',
        exerciseId: 'builtin:arnold-press',
        history: [gym.Set(weight: 20, reps: 10)],
      );
      expect(swapped.exercises[1].name, 'Arnold Press');
      expect(swapped.exercises[1].sets.single.weight, 20);
      expect(
        WorkoutToday.swappedFromName(swapped.exercises[1]),
        'Overhead Press',
      );
      final restored = WorkoutToday.restore(swapped);
      expect(restored.exercises[1].name, 'Overhead Press');
      expect(restored.exercises[1].sets.single.weight, 40);

      final undone = WorkoutSessionEdits.undoSwap(swapped, 1);
      expect(undone.exercises[1].name, 'Overhead Press');
      expect(undone.exercises[1].adjustments, isNull);
    });

    test('adjustments survive JSON, as a synced or backed-up draft', () {
      final swapped = WorkoutSessionEdits.deferToEnd(
        WorkoutSessionEdits.swapForToday(
          base,
          0,
          name: 'Dumbbell Press',
          exerciseId: 'builtin:dumbbell-press',
          history: const [],
        ),
        0,
      );
      final copy = WorkoutSession.fromJson(swapped.toJson());
      final restored = WorkoutToday.restore(copy);
      expect(restored.exercises.first.name, 'Bench Press');
    });

    test(
      'a new week from a log with today changes uses the original lineup',
      () {
        final logged =
            WorkoutToday.finalize(
              WorkoutSessionEdits.withSkipped(
                WorkoutSessionEdits.swapForToday(
                  draft([
                    Exercise(
                      name: 'Bench Press',
                      exerciseId: 'builtin:bench-press',
                      sets: [pending(80, 5), pending(80, 5), pending(80, 5)],
                    ),
                    Exercise(
                      name: 'Overhead Press',
                      exerciseId: 'builtin:overhead-press',
                      sets: [pending(40, 8), pending(40, 8)],
                    ),
                  ]),
                  0,
                  name: 'Dumbbell Press',
                  exerciseId: 'builtin:dumbbell-press',
                  history: const [],
                ),
                1,
                true,
              ),
              confirmRemaining: false,
            ).copyWith(
              isCompleted: true,
              planExerciseIds: [
                'builtin:bench-press',
                'builtin:overhead-press',
              ],
            );
        final next = WorkoutSessionInitializer.initialize(
          plan: plan,
          week: week2,
          previousSession: logged,
          lastSession: logged,
        );
        expect(next.exercises.map((e) => e.name), [
          'Bench Press',
          'Overhead Press',
        ]);
        expect(next.exercises[1].sets, hasLength(2));
        expect(next.exercises.every((e) => e.adjustments == null), isTrue);
      },
    );
  });

  group('supersets', () {
    final paired = draft([
      Exercise(
        name: 'A',
        supersetGroup: 'A',
        sets: [pending(1, 1), pending(1, 1)],
      ),
      Exercise(
        name: 'B',
        supersetGroup: 'A',
        sets: [pending(1, 1), pending(1, 1)],
      ),
      Exercise(name: 'C', sets: [pending(1, 1)]),
    ]);

    test(
      'advance stays inside the superset even with earlier pending sets',
      () {
        final session = draft([
          paired.exercises.last,
          ...paired.exercises.take(2),
        ]);
        final one = WorkoutSessionEdits.withSetDone(session, 1, 0, true);
        expect(WorkoutToday.advanceAfter(one, 1, 0), (exercise: 2, set: 0));
      },
    );

    test('the next set alternates round by round', () {
      expect(WorkoutToday.nextSet(paired), (exercise: 0, set: 0));
      final one = WorkoutSessionEdits.withSetDone(paired, 0, 0, true);
      expect(WorkoutToday.advanceAfter(one, 0, 0), (exercise: 1, set: 0));
      final two = WorkoutSessionEdits.withSetDone(one, 1, 0, true);
      expect(WorkoutToday.roundComplete(two, 1, 0), isTrue);
      expect(WorkoutToday.nextSet(two), (exercise: 0, set: 1));
    });

    test('breaking the pairing for today runs them one after the other', () {
      final broken = WorkoutSessionEdits.withUnlinked(paired, 0, true);
      expect(WorkoutToday.supersetOf(broken.exercises, 0), isNull);
      final one = WorkoutSessionEdits.withSetDone(broken, 0, 0, true);
      expect(WorkoutToday.nextSet(one), (exercise: 0, set: 1));
      expect(WorkoutToday.restore(broken).exercises.first.adjustments, isNull);
    });
  });

  group('progression', () {
    test('one completed set cannot earn a three-set increase', () {
      expect(
        LoadProgression.suggest(
          rule: const ProgressionRule(
            model: ProgressionModel.doubleProgression,
          ),
          last: [done(50, 12)],
          rowCount: 3,
          mode: LoadMode.weight,
          unit: 'kg',
        ),
        isNull,
      );
    });

    test('total reps gives an actionable target before the load step', () {
      final result = LoadProgression.suggest(
        rule: const ProgressionRule(
          model: ProgressionModel.totalReps,
          targetTotal: 24,
        ),
        last: [done(50, 10), done(50, 8)],
        rowCount: 2,
        mode: LoadMode.weight,
        unit: 'kg',
      );
      expect(result!.targets.map((t) => t.reps), [10, 9]);
      expect(result.target, contains('19 total reps'));
    });

    test('double progression adds reps, then load at the top', () {
      const rule = ProgressionRule(
        model: ProgressionModel.doubleProgression,
        repsMin: 8,
        repsMax: 12,
      );
      final reps = LoadProgression.suggest(
        rule: rule,
        last: [done(40, 12), done(40, 10)],
        rowCount: 2,
        mode: LoadMode.weight,
        unit: 'kg',
      )!;
      expect(reps.targets.map((s) => s.weight), [40, 40]);
      expect(reps.targets.map((s) => s.reps), [12, 11]);
      final load = LoadProgression.suggest(
        rule: rule,
        last: [done(40, 12), done(40, 12)],
        rowCount: 2,
        mode: LoadMode.weight,
        unit: 'kg',
      )!;
      expect(load.targets.map((s) => s.weight), [42.5, 42.5]);
      expect(load.targets.map((s) => s.reps), [8, 8]);
      expect(load.reason, contains('12'));
    });

    test('an assisted lift progresses by taking help away', () {
      final s = LoadProgression.suggest(
        rule: const ProgressionRule(model: ProgressionModel.linear),
        last: [done(-20, 8)],
        rowCount: 1,
        mode: LoadMode.assisted,
        unit: 'kg',
        plan: [SetTemplate(reps: 8, weight: -20)],
      )!;
      expect(s.targets.single.weight, -17.5);
      expect(s.target, contains('assist'));
    });

    test('holds progress by time, and manual suggests nothing', () {
      final hold = LoadProgression.suggest(
        rule: const ProgressionRule(model: ProgressionModel.linear),
        last: [done(0, 60)],
        rowCount: 1,
        mode: LoadMode.weight,
        unit: 'kg',
        timed: true,
      )!;
      expect(hold.targets.single.reps, 65);
      expect(
        LoadProgression.suggest(
          rule: ProgressionRule.manual,
          last: [done(40, 8)],
          rowCount: 1,
          mode: LoadMode.weight,
          unit: 'kg',
        ),
        isNull,
      );
    });

    test('top set and back-offs', () {
      final s = LoadProgression.suggest(
        rule: const ProgressionRule(
          model: ProgressionModel.topSet,
          backoffPercent: 10,
        ),
        last: [gym.Set(weight: 100, reps: 5, rpe: 8, done: true), done(90, 5)],
        rowCount: 3,
        mode: LoadMode.weight,
        unit: 'kg',
      )!;
      expect(s.targets.map((t) => t.weight), [102.5, 92.5, 92.5]);
    });

    test('applying targets never overwrites a confirmed row', () {
      final session = draft([
        Exercise(name: 'Bench Press', sets: [done(80, 5), pending(80, 5)]),
      ]);
      final applied = WorkoutSessionEdits.applyTargets(session, 0, [
        gym.Set(weight: 85, reps: 5),
        gym.Set(weight: 85, reps: 5),
      ]);
      expect(applied.exercises.single.sets.map((s) => s.weight), [80, 85]);
      expect(
        applied.exercises.single.adjustments?[TodayAdjustments.progression],
        'applied',
      );
    });

    test('rules round-trip and manual stores nothing', () {
      expect(ProgressionRule.manual.toMap(), isNull);
      final rule = ProgressionRule.fromMap(
        const ProgressionRule(
          model: ProgressionModel.totalReps,
          incrementKg: 1.25,
          targetTotal: 40,
        ).toMap(),
      );
      expect(rule.model, ProgressionModel.totalReps);
      expect(rule.incrementKg, 1.25);
      expect(rule.targetTotal, 40);
    });

    group('a plan with a fixed rep count', () {
      final threeByFive = [
        for (var i = 0; i < 3; i++) SetTemplate(reps: 5, weight: 100),
      ];
      final last = [done(100, 5), done(100, 5), done(100, 5)];

      test('total reps aims at the plan\'s own total', () {
        final s = LoadProgression.suggest(
          rule: const ProgressionRule(model: ProgressionModel.totalReps),
          last: last,
          rowCount: 3,
          mode: LoadMode.weight,
          unit: 'kg',
          plan: threeByFive,
        )!;
        expect(s.reason, startsWith('15 of 15'));
        expect(s.targets.map((t) => t.weight), [102.5, 102.5, 102.5]);
        expect(s.targets.map((t) => t.reps), [5, 5, 5]);
      });

      test('double progression adds load at the plan\'s reps', () {
        final s = LoadProgression.suggest(
          rule: const ProgressionRule(
            model: ProgressionModel.doubleProgression,
          ),
          last: last,
          rowCount: 3,
          mode: LoadMode.weight,
          unit: 'kg',
          plan: threeByFive,
        )!;
        expect(s.targets.map((t) => t.weight), [102.5, 102.5, 102.5]);
        expect(s.targets.map((t) => t.reps), [5, 5, 5]);
      });

      test('the default total is the sum of the plan\'s reps', () {
        expect(
          LoadProgression.defaultTargetTotal(
            plan: [
              SetTemplate(reps: 5, weight: 0),
              SetTemplate(reps: 3, weight: 0),
            ],
            rowCount: 2,
          ),
          8,
        );
        expect(
          LoadProgression.defaultTargetTotal(
            plan: [
              for (var i = 0; i < 3; i++)
                SetTemplate(reps: 8, weight: 0, repsMin: 8, repsMax: 12),
            ],
            rowCount: 3,
          ),
          36,
        );
      });
    });
  });

  group('sets marked done are kept', () {
    Exercise bench(List<gym.Set> sets, {Map<String, dynamic>? adjustments}) =>
        Exercise(
          name: 'Bench Press',
          exerciseId: 'builtin:bench-press',
          sets: sets,
          adjustments: adjustments,
        );
    Exercise press(List<gym.Set> sets) => Exercise(
      name: 'Overhead Press',
      exerciseId: 'builtin:overhead-press',
      sets: sets,
    );
    WorkoutSession logged(WorkoutSession session) =>
        WorkoutToday.finalize(session, confirmRemaining: false).copyWith(
          isCompleted: true,
          planExerciseIds: ['builtin:bench-press', 'builtin:overhead-press'],
        );
    WorkoutSession nextWeek(WorkoutSession log) =>
        WorkoutSessionInitializer.initialize(
          plan: plan,
          week: week2,
          previousSession: log,
          lastSession: log,
        );

    test('swap for today leaves an exercise with sets done as it is', () {
      final session = draft([
        bench([done(75, 5), done(75, 5), pending(75, 5)]),
      ]);
      final swapped = WorkoutSessionEdits.swapForToday(
        session,
        0,
        name: 'Dumbbell Press',
        exerciseId: 'builtin:dumbbell-press',
        history: const [],
      );
      expect(swapped.exercises.single.name, 'Bench Press');
      expect(WorkoutToday.isSwapped(swapped.exercises.single), isFalse);
      final log = WorkoutToday.finalize(swapped, confirmRemaining: false);
      expect(log.exercises.single.sets.map((s) => s.weight), [75, 75]);
    });

    test('replace leaves an exercise with sets done as it is', () {
      final session = draft([
        bench([done(75, 5), pending(75, 5)]),
      ]);
      final replaced = WorkoutSessionEdits.replace(
        session,
        0,
        replaced: session.exercises.single,
        name: 'Dumbbell Press',
        exerciseId: 'builtin:dumbbell-press',
        history: const [],
      );
      expect(replaced, isNull);
    });

    test('skip today leaves an exercise with sets done as it is', () {
      final session = draft([
        bench([done(75, 5), pending(75, 5)]),
      ]);
      final skipped = WorkoutSessionEdits.withSkipped(session, 0, true);
      expect(WorkoutToday.isSkipped(skipped.exercises.single), isFalse);
    });

    test('a skipped exercise still logs the sets marked done', () {
      // Skipped before the menu stopped offering it, or on another device.
      final session = draft([
        bench(
          [done(75, 5), pending(75, 5), pending(75, 5)],
          adjustments: {TodayAdjustments.skipped: true},
        ),
      ]);
      final counts = WorkoutToday.finishCounts(session);
      expect(counts.performed, 1);
      expect(counts.populatedPending, 0);
      final log = WorkoutToday.finalize(session, confirmRemaining: true);
      expect(log.exercises.single.sets.map((s) => s.weight), [75]);
      expect(log.exercises.single.unperformed, hasLength(2));
    });

    test('a swap with no history adds empty rows', () {
      final session = draft([
        Exercise(
          name: 'Plank',
          exerciseId: 'builtin:plank',
          sets: [pending(0, 60), pending(0, 45)],
        ),
      ]);
      final swapped = WorkoutSessionEdits.swapForToday(
        session,
        0,
        name: 'Bench Press',
        exerciseId: 'builtin:bench-press',
        history: const [],
      );
      expect(
        [for (final s in swapped.exercises.single.sets) (s.weight, s.reps)],
        [(0.0, 0), (0.0, 0)],
      );
      expect(swapped.exercises.single.sets.every((s) => !s.performed), isTrue);
      final log = WorkoutToday.finalize(swapped, confirmRemaining: true);
      expect(log.exercises.single.sets, isEmpty);
    });

    test('a replacement with no history adds empty rows', () {
      final session = draft([
        Exercise(
          name: 'Plank',
          exerciseId: 'builtin:plank',
          sets: [pending(0, 60), pending(0, 45)],
        ),
      ]);
      final replaced =
          WorkoutSessionEdits.replace(
            session,
            0,
            replaced: session.exercises.single,
            name: 'Bench Press',
            exerciseId: 'builtin:bench-press',
            history: const [],
          )!.session;
      expect(
        [
          for (final s in replaced.exercises.single.sets)
            (s.weight, s.reps, s.done),
        ],
        [(0.0, 0, false), (0.0, 0, false)],
      );
    });

    test('a set added to a log takes one left for next time', () {
      final log = logged(
        draft([
          bench([done(80, 5), done(80, 5), pending(80, 5)]),
          press([done(40, 8), done(40, 8)]),
        ]),
      );
      final added = WorkoutSessionEdits.addSet(log, 0, lastLogged: () => null);
      expect(added.exercises.first.sets, hasLength(3));
      expect(added.exercises.first.unperformed, isNull);
      expect(nextWeek(added).exercises.first.sets, hasLength(3));
    });

    test('a set added to a log keeps the left-out rows in place', () {
      final log = logged(
        draft([
          bench([done(80, 5), pending(70, 5), done(60, 8)]),
          press([done(40, 8), pending(40, 8)]),
        ]),
      );
      final added = WorkoutSessionEdits.addSet(log, 1, lastLogged: () => null);
      expect(added.exercises[1].sets, hasLength(2));
      expect(added.exercises[1].unperformed, isNull);
      final next = nextWeek(added);
      expect(next.exercises[0].sets.map((s) => s.weight), [80, 70, 60]);
      expect(next.exercises[1].sets, hasLength(2));
      // A row added to a log with nothing left over is extra work.
      final extra = WorkoutSessionEdits.addSet(
        added,
        1,
        lastLogged: () => null,
      );
      expect(extra.exercises[1].sets, hasLength(3));
    });

    test('a log keeps only what next week needs', () {
      final session = draft([
        bench(
          [pending(80, 5), pending(80, 5), pending(80, 5)],
          adjustments: {
            TodayAdjustments.skipped: true,
            TodayAdjustments.progression: 'kept',
          },
        ),
        press([done(40, 8), done(40, 8)]).copyWith(
          supersetGroup: 'A',
          adjustments: {
            TodayAdjustments.unlinked: true,
            TodayAdjustments.progression: 'applied',
            TodayAdjustments.deferredFrom: 0,
          },
        ),
      ]);
      final log = logged(session);
      expect(log.exercises[0].adjustments, isNull);
      expect(log.exercises[1].adjustments, {TodayAdjustments.deferredFrom: 0});
      final next = nextWeek(log);
      expect(next.exercises.map((e) => e.name), [
        'Overhead Press',
        'Bench Press',
      ]);
      expect(next.exercises[1].sets, hasLength(3));
      expect(next.exercises.every((e) => e.adjustments == null), isTrue);
    });

    test('replacing a swapped-in exercise still gives the original back', () {
      final swapped = WorkoutSessionEdits.deferToEnd(
        WorkoutSessionEdits.swapForToday(
          draft([
            bench([pending(80, 5)]),
            press([pending(40, 8)]),
          ]),
          0,
          name: 'Dumbbell Press',
          exerciseId: 'builtin:dumbbell-press',
          history: const [],
        ),
        0,
      );
      final replaced =
          WorkoutSessionEdits.replace(
            swapped,
            1,
            replaced: swapped.exercises[1],
            name: 'Incline Press',
            exerciseId: 'builtin:incline-bench-press',
            history: const [],
          )!.session;
      final restored = WorkoutToday.restore(replaced);
      expect(restored.exercises.map((e) => e.name), [
        'Bench Press',
        'Overhead Press',
      ]);
    });

    test('Previous lines up with the rows a short day left out', () {
      final log =
          WorkoutToday.finalize(
            draft([
              bench([done(80, 3), pending(70, 5), done(60, 8)]),
            ]),
            confirmRemaining: false,
          ).exercises.single;
      final aligned = WorkoutToday.alignPrevious(
        log.sets,
        WorkoutToday.omittedRowsOf(log),
      );
      expect([for (final s in aligned) s?.weight], [80, null, 60]);
      // Left out at the end: nothing to move.
      final tail =
          WorkoutToday.finalize(
            draft([
              bench([done(80, 3), pending(70, 5)]),
            ]),
            confirmRemaining: false,
          ).exercises.single;
      expect(
        WorkoutToday.alignPrevious(
          tail.sets,
          WorkoutToday.omittedRowsOf(tail),
        ).map((s) => s?.weight),
        [80],
      );
    });
  });

  group('load modes', () {
    test('assistance is entered and shown positive, stored negative', () {
      expect(LoadMode.assisted.toStored(20), -20);
      expect(LoadMode.assisted.shown(-20), 20);
      expect(LoadMode.added.describe(0, 'kg'), 'BW');
      expect(LoadMode.added.describe(10, 'kg'), 'BW + 10 kg');
      expect(LoadMode.assisted.describe(-20, 'lbs'), contains('assist'));
      expect(
        LoadMode.resolve(name: 'Pull-ups', weights: const [-10]),
        LoadMode.assisted,
      );
      expect(
        LoadMode.resolve(name: 'Pull-ups', stored: 'weight'),
        LoadMode.weight,
      );
    });
  });
}
