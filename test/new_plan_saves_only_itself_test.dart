import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_progress.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/repositories/split_repository.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_graph.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/training_block_restore.dart';
import 'package:gymapp/services/training_recovery_snapshots.dart';
import 'package:gymapp/utils/training_block_identity.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/hive_test_harness.dart';

/// A new plan or split is added to what is saved. It used to save every
/// workout again, which took seconds on a long history.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final storage = HiveTestHarness();
  const split = 'split';
  const workouts = 40;

  Box<dynamic> operations() =>
      Hive.box<dynamic>(HiveService.trainingOperationsBox);

  WorkoutPlan plan(String name, {String lift = 'Bench Press'}) => WorkoutPlan(
    name: name,
    splitId: split,
    exercises: [ExerciseTemplate(name: lift, sets: 3)],
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TrainingBlockRestore.recoveryFailure.value = null;
    await storage.open(includeSplits: true);
    // The folder the safety copies go to outlives a test.
    await TrainingBlockRestore().removeOwnerRecovery(null);
    await HiveService.putSplitRaw(
      Split(id: split, name: 'My Split', createdAt: DateTime(2026)),
    );
    await TrainingBlockMigration().normalize(ownerId: null);
  });
  tearDown(() async {
    TrainingBlockRestore.recoveryFailure.value = null;
    await storage.close();
  });

  Future<void> trainFor(WorkoutPlan plan) async {
    final week = HiveService.getAllTrainingWeeksRaw().first;
    for (var i = 0; i < workouts; i++) {
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: 'workout-$i',
          planId: plan.id,
          planName: plan.name,
          splitId: split,
          trainingWeekId: week.id,
          weekNumber: week.number,
          date: DateTime(2026, 1, 1 + i),
          updatedAt: DateTime(2026, 1, 1 + i),
          exercises: [
            Exercise(
              name: 'Bench Press',
              exerciseId: ExerciseCatalog.identity('Bench Press'),
              sets: [gym.Set(reps: 8, weight: 60.0 + i)],
            ),
          ],
        ),
      );
    }
  }

  /// How many rows each box is asked to save while [action] runs.
  Future<Map<String, int>> written(Future<void> Function() action) async {
    final counts = <String, int>{};
    final watched = [
      for (final (name, box) in <(String, Box<dynamic>)>[
        ('splits', Hive.box<Split>(HiveService.splitsBox)),
        ('blocks', Hive.box<TrainingBlock>(HiveService.trainingBlocksBox)),
        ('weeks', Hive.box<TrainingWeek>(HiveService.trainingWeeksBox)),
        ('plans', Hive.box<WorkoutPlan>(HiveService.plansBox)),
        ('sessions', Hive.box<WorkoutSession>(HiveService.sessionsBox)),
        ('progress', Hive.box<WorkoutProgress>(HiveService.workoutProgressBox)),
      ])
        box.watch().listen((_) => counts[name] = (counts[name] ?? 0) + 1),
    ];
    await action();
    await Future<void>.delayed(Duration.zero);
    for (final subscription in watched) {
      await subscription.cancel();
    }
    return counts;
  }

  Future<bool> tookSafetyCopy() => TrainingRecoverySnapshots.exists(
    TrainingBlockRestore().snapshotPath(null),
  );

  group('a new plan', () {
    late WorkoutPlan first;
    setUp(() async {
      first = plan('Push');
      await HiveService.createPlan(first);
      await trainFor(first);
    });

    test('saves the plan and its place, and no workout again', () async {
      final kept = HiveService.getAllSessionsRaw();
      final next = plan('Pull');
      expect(await written(() => HiveService.createPlan(next)), {
        'plans': 1,
        'progress': 1,
      });
      expect(await tookSafetyCopy(), isFalse);
      expect(operations().isEmpty, isTrue);

      final now = HiveService.getAllSessionsRaw();
      expect(now, hasLength(workouts));
      for (final (i, session) in now.indexed) {
        expect(identical(session, kept[i]), isTrue);
      }
      final saved = HiveService.getPlanById(next.id!)!;
      expect(saved.name, 'Pull');
      expect(saved.dirty, isTrue);
      expect(saved.updatedAt, isNotNull);
      expect(
        saved.exercises.single.exerciseId,
        ExerciseCatalog.identity('Bench Press'),
      );
      final progress = HiveService.progressForPlan(split, next.id!)!;
      expect(progress.dirty, isTrue);
      expect(progress.state, WorkoutProgressState.ready);
      expect(progress.availableWeekIds, [progress.activeWeekId]);
      expect(
        progress.revision,
        isNot(initialProgressRevision(split, next.id!)),
      );
      HiveService.readTrainingGraph(ownerId: null).validate();
    });

    test('saves the later week it starts in', () async {
      final block = HiveService.getAllTrainingBlocksRaw().single;
      final third = HiveService.startingWeeksForBlock(split, block.id)[2];
      final next = plan('Pull');
      expect(
        await written(
          () => HiveService.createPlan(next, startingWeekId: third.id),
        ),
        {'weeks': 1, 'plans': 1, 'progress': 1},
      );
      expect(
        HiveService.progressForPlan(split, next.id!)!.activeWeekId,
        third.id,
      );
      expect(HiveService.getTrainingWeekById(third.id)!.number, 3);
      HiveService.readTrainingGraph(ownerId: null).validate();
    });

    test('saves an exercise this device has not seen', () async {
      final next = plan('Pull', lift: 'Sled zigzag');
      await HiveService.createPlan(next);
      final id = HiveService.getPlanById(next.id!)!.exercises.single.exerciseId;
      expect(ExerciseCatalog.stored.map((d) => d.id), contains(id));
      expect(ExerciseCatalog.getById(id!)!.name, 'Sled zigzag');
      expect(ExerciseCatalog.getById(id)!.dirty, isTrue);
    });

    test('is refused when it is already saved', () async {
      await expectLater(HiveService.createPlan(first), throwsStateError);
      expect(HiveService.getPlans(), hasLength(1));
      expect(TrainingBlockRestore.recoveryFailure.value, isNull);
    });

    test('takes a safety copy when saved workouts change with it', () async {
      // A workout from an app version without training weeks gets its week.
      final old = HiveService.getSessionById('workout-0')!;
      await HiveService.putSessionRaw(old.copyWith(trainingWeekId: null));
      final next = plan('Pull');
      final counts = await written(() => HiveService.createPlan(next));
      expect(counts['sessions'], workouts);
      expect(await tookSafetyCopy(), isTrue);
      expect(HiveService.getPlanById(next.id!), isNotNull);
      expect(
        HiveService.getSessionById('workout-0')!.trainingWeekId,
        isNotNull,
      );
      expect(
        HiveService.getSessionById(
          'workout-0',
        )!.exercises.single.sets.single.weight,
        60,
      );
    });
  });

  test("a split's first plan makes its first block the usual length", () async {
    expect(
      HiveService.getAllTrainingBlocksRaw().single.plannedWeekCount,
      isNot(kDefaultBlockWeeks),
    );
    final counts = await written(() => HiveService.createPlan(plan('Push')));
    expect(counts, {'blocks': 1, 'plans': 1, 'progress': 1});
    final block = HiveService.getAllTrainingBlocksRaw().single;
    expect(block.plannedWeekCount, kDefaultBlockWeeks);
    expect(block.dirty, isTrue);
    expect(await tookSafetyCopy(), isFalse);
  });

  test('a new split saves itself, a block and a week', () async {
    final first = plan('Push');
    await HiveService.createPlan(first);
    await trainFor(first);
    final other = Split(
      id: 'other',
      name: 'Other',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      dirty: true,
    );
    expect(await written(() => SplitRepository().upsertSplit(other)), {
      'splits': 1,
      'blocks': 1,
      'weeks': 1,
    });
    expect(await tookSafetyCopy(), isFalse);
    final block = HiveService.getAllTrainingBlocksRaw().singleWhere(
      (b) => b.splitId == 'other',
    );
    expect(block.plannedWeekCount, kDefaultBlockWeeks);
    expect(HiveService.weeksForBlock('other', block.id), hasLength(1));
    HiveService.readTrainingGraph(ownerId: null).validate();
  });

  group('one stopped part-way', () {
    late WorkoutPlan first;
    late WorkoutPlan next;
    late TrainingBlockGraph before;
    late TrainingBlockGraph graph;
    late String weekId;
    setUp(() async {
      first = plan('Push');
      await HiveService.createPlan(first);
      await trainFor(first);
      final block = HiveService.getAllTrainingBlocksRaw().single;
      weekId = HiveService.startingWeeksForBlock(split, block.id)[1].id;
      next =
          plan('Pull')
            ..id = 'next'
            ..updatedAt = SyncClock.now()
            ..dirty = true;
      before = HiveService.readTrainingGraph(ownerId: null);
      graph = TrainingBlockMigration.prepareGraph(
        before.copyWith(plans: [...before.plans, next]),
        rescue: true,
      ).explicitPlanRevisions({'next'}).withStartingWeek('next', weekId);
    });

    Future<void> stopAt(String phase) => expectLater(
      SyncService.instance.runExclusiveLocalMutation(
        () => TrainingBlockRestore(
          onPhase: (at) async {
            if (at == phase) throw StateError('stopped');
          },
        ).addUnderGate(before: before, graph: graph),
      ),
      throwsStateError,
    );

    void expectWhole() {
      expect(operations().isEmpty, isTrue);
      expect(HiveService.getPlanById('next')!.name, 'Pull');
      expect(HiveService.getTrainingWeekById(weekId), isNotNull);
      final progress = HiveService.progressForPlan(split, 'next')!;
      expect(progress.activeWeekId, weekId);
      expect(
        progress.revision,
        graph.progress.singleWhere((p) => p.planId == 'next').revision,
      );
      expect(HiveService.getSessions(), hasLength(workouts));
      HiveService.readTrainingGraph(ownerId: null).validate();
    }

    for (final phase in ['addition', 'parents', 'plans', 'progress']) {
      test('after "$phase" is finished at the next launch', () async {
        await stopAt(phase);
        // Until then the workout screens wait, and the copy offered there has
        // the whole history.
        final failure = TrainingBlockRestore.recoveryFailure.value!;
        expect(
          await TrainingRecoverySnapshots.read(failure.safetySnapshotPath!),
          contains('workout-${workouts - 1}'),
        );
        await storage.reopen();
        await TrainingBlockRestore().recover(ownerId: null);
        await TrainingBlockMigration().normalize(ownerId: null);
        expectWhole();
        expect(TrainingBlockRestore.recoveryFailure.value, isNull);
      });
    }

    test('is finished before the next plan is added', () async {
      await stopAt('plans');
      final third = plan('Legs');
      await HiveService.createPlan(third);
      expectWhole();
      expect(HiveService.getPlans(), hasLength(3));
      expect(HiveService.progressForPlan(split, third.id!), isNotNull);
    });

    test('keeps what was changed or deleted since', () async {
      await stopAt('plans');
      await HiveService.putPlanRaw(
        HiveService.getPlanById('next')!.copyWith(name: 'Renamed'),
      );
      await TrainingBlockMigration().normalize(ownerId: null);
      expect(HiveService.getPlanById('next')!.name, 'Renamed');

      await operations().clear();
      await HiveService.softDeletePlan('next');
      await operations().put('addition', {
        'ownerId': null,
        'rows':
            '{"plans":[{"id":"next","name":"Pull","splitId":"$split","exercises":[]}]}',
      });
      await TrainingBlockMigration().normalize(ownerId: null);
      expect(HiveService.getPlanById('next')!.deletedAt, isNotNull);
      expect(HiveService.getPlans(), hasLength(1));
      expect(operations().isEmpty, isTrue);
    });

    test('is not given to another account', () async {
      await stopAt('addition');
      await expectLater(
        TrainingBlockRestore().recoverAddition(ownerId: 'someone-else'),
        throwsStateError,
      );
      expect(HiveService.getPlanById('next'), isNull);
      expect(operations().containsKey('addition'), isTrue);
    });
  });
}
