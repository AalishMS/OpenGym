import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/completion_transition.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_progress.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_lifecycle.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/utils/training_block_identity.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/hive_test_harness.dart';

void main() {
  final storage = HiveTestHarness();
  final now = DateTime.utc(2026, 10, 28);
  const splitId = '05120ff6-66b5-48cd-9808-141bcb949f24';
  late TrainingBlockRepository repository;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await storage.open(includeSplits: true);
    await HiveService.putSplitRaw(
      Split(id: splitId, name: 'A', createdAt: now),
    );
    repository = TrainingBlockRepository(ownerId: () => null);
  });
  tearDown(storage.close);

  test(
    'intended duration persists while weeks allocate lazily; adapters round trip',
    () async {
      final block = await repository.createBlock(
        splitId: splitId,
        name: ' Build ',
        weekCount: 3,
      );
      expect(block.name, 'Build');
      expect(repository.weeksForBlock(splitId, block.id).map((w) => w.number), [
        1,
      ]);
      expect(block.plannedWeekCount, 3);
      expect(HiveService.getAllSessionsRaw(), isEmpty);
      await Hive.box<TrainingBlock>(HiveService.trainingBlocksBox).close();
      await Hive.openBox<TrainingBlock>(HiveService.trainingBlocksBox);
      expect(
        repository.blocksForSplit(splitId).single.toJson(),
        block.toJson(),
      );
      expect(TrainingBlock.fromJson(block.toJson()).toJson(), block.toJson());
      final week = repository.weeksForBlock(splitId, block.id).first;
      expect(TrainingWeek.fromJson(week.toJson()).toJson(), week.toJson());
      expect((await repository.appendWeek(splitId, block.id)).number, 2);
    },
  );

  test(
    'mutations reject invalid owner, split, names, counts and reorder sets',
    () async {
      for (final name in ['', ' ' * 3, 'a' * 41]) {
        await expectLater(
          repository.createBlock(splitId: splitId, name: name, weekCount: 1),
          throwsArgumentError,
        );
      }
      for (final count in [0, 53]) {
        await expectLater(
          repository.createBlock(splitId: splitId, name: 'A', weekCount: count),
          throwsArgumentError,
        );
      }
      await expectLater(
        repository.createBlock(splitId: 'missing', name: 'A', weekCount: 1),
        throwsStateError,
      );
      await HiveService.putSplitRaw(
        Split(id: 'foreign', name: 'Foreign', createdAt: now, userId: 'other'),
      );
      await expectLater(
        repository.createBlock(splitId: 'foreign', name: 'A', weekCount: 1),
        throwsStateError,
      );
      final a = await repository.createBlock(
        splitId: splitId,
        name: 'A',
        weekCount: 1,
      );
      final b = await repository.createBlock(
        splitId: splitId,
        name: 'B',
        weekCount: 1,
      );
      await expectLater(repository.appendWeek('other', a.id), throwsStateError);
      await expectLater(
        repository.reorderBlocks(splitId, [a.id, a.id]),
        throwsArgumentError,
      );
      await repository.reorderBlocks(splitId, [b.id, a.id]);
      expect(repository.blocksForSplit(splitId).map((b) => b.id), [b.id, a.id]);
      await repository.renameBlock(splitId, a.id, ' Renamed ');
      expect(repository.blocksForSplit(splitId).last.name, 'Renamed');
    },
  );

  test(
    'interrupted creation retries the fixed IDs without a second block',
    () async {
      final b = TrainingBlock(
        id: 'fixed-block',
        splitId: splitId,
        name: 'Build',
        position: 0,
        createdAt: now,
        dirty: true,
      );
      final w = TrainingWeek(
        id: 'fixed-week',
        splitId: splitId,
        blockId: b.id,
        number: 1,
        createdAt: now,
        dirty: true,
      );
      await Hive.box<dynamic>(HiveService.trainingOperationsBox).put('create', {
        'ownerId': null,
        'block': b.toJson(),
        'weeks': [w.toJson()],
      });
      final result = await repository.createBlock(
        splitId: splitId,
        name: 'Build',
        weekCount: 1,
      );
      expect(result.id, b.id);
      expect(repository.blocksForSplit(splitId), hasLength(1));
      expect(repository.weeksForBlock(splitId, b.id).single.id, w.id);
    },
  );

  test(
    'completion evidence survives Hive and clears without clearing other fields',
    () async {
      final evidence = CompletionTransition(
        expectedRevision: 'old',
        sourceWeekId: 'w',
        nextWeekId: null,
        resultRevision: 's',
        committedAt: now,
      );
      final session = WorkoutSession(
        id: 's',
        date: now,
        planName: 'Push',
        exercises: [],
        splitId: splitId,
        trainingWeekId: 'w',
        completionTransition: evidence.toJson(),
        deletedAt: now,
        userId: 'owner',
      );
      await HiveService.putSessionRaw(session);
      await Hive.box<WorkoutSession>(HiveService.sessionsBox).close();
      await Hive.openBox<WorkoutSession>(HiveService.sessionsBox);
      final saved = HiveService.getSessionById('s')!;
      expect(saved.completionTransition, evidence.toJson());
      expect(
        saved.copyWith(completionTransition: null).completionTransition,
        isNull,
      );
      expect(saved.copyWith().completionTransition, evidence.toJson());
      expect(saved.copyWith(deletedAt: null, userId: null).deletedAt, isNull);
      expect(saved.copyWith(deletedAt: null, userId: null).userId, isNull);
      expect(
        () => WorkoutSession.fromJson({
          ...saved.toJson(),
          'completionTransition': {'sourceWeekId': 'w'},
        }),
        throwsFormatException,
      );
    },
  );

  test(
    'slot queries retain multiple session IDs and nullable fields clear explicitly',
    () async {
      final b = await repository.createBlock(
        splitId: splitId,
        name: 'A',
        weekCount: 1,
      );
      final w = repository.weeksForBlock(splitId, b.id).single;
      for (final id in ['one', 'two']) {
        await HiveService.putSessionRaw(
          WorkoutSession(
            id: id,
            date: now,
            planName: 'Push',
            planId: 'p',
            splitId: splitId,
            trainingWeekId: w.id,
            exercises: [],
          ),
        );
      }
      expect(
        repository
            .sessionsForPlanWeek(splitId, 'p', w.id)
            .map((s) => s.id)
            .toSet(),
        {'one', 'two'},
      );
      final s = HiveService.getSessionById('one')!;
      expect(WorkoutSession.fromJson(s.toJson()).trainingWeekId, w.id);
      expect(s.copyWith().trainingWeekId, w.id);
      expect(s.copyWith(trainingWeekId: null).trainingWeekId, isNull);
      expect(s.copyWith(planId: null).planId, isNull);
      expect(
        () => WorkoutSession.fromJson({
          ...s.toJson(),
          'trainingSchemaVersion': 99,
        }),
        throwsFormatException,
      );
      final progress = WorkoutProgress(
        id: 'progress',
        splitId: splitId,
        planId: 'p',
        activeWeekId: w.id,
        revision: 'r',
        state: WorkoutProgressState.ready,
      );
      expect(
        WorkoutProgress.fromJson(progress.toJson()).toJson(),
        progress.toJson(),
      );
      await HiveService.putWorkoutProgressRaw(progress);
      await Hive.box<WorkoutProgress>(HiveService.workoutProgressBox).close();
      await Hive.openBox<WorkoutProgress>(HiveService.workoutProgressBox);
      expect(repository.progressForPlan(splitId, 'p')!.revision, 'r');
    },
  );

  test('a stale save keeps the week a workout was moved to', () async {
    await HiveService.putPlanRaw(
      WorkoutPlan(id: 'p', splitId: splitId, name: 'Push', exercises: []),
    );
    await HiveService.putSessionRaw(
      WorkoutSession(
        id: 'timer',
        splitId: splitId,
        planId: 'p',
        planName: 'Push',
        date: now,
        isCompleted: false,
        startedAt: now,
        durationSeconds: 40,
        exercises: [
          Exercise(name: 'Squat', sets: [gym.Set(weight: 80, reps: 8)]),
        ],
      ),
    );
    await TrainingBlockMigration().normalize(ownerId: null);
    final stale = HiveService.getSessionById('timer')!;
    final week = HiveService.getTrainingWeekById(stale.trainingWeekId!)!;
    await HiveService.persistTrainingWeekRebase(
      week.copyWith(number: 2),
      ownerId: null,
    );
    await HiveService.upsertSession(stale.copyWith(durationSeconds: 55));
    final saved = HiveService.getSessionById('timer')!;
    expect(saved.weekNumber, 2);
    expect(saved.trainingWeekId, week.id);
    expect(saved.durationSeconds, 55);
    expect(saved.exercises.single.sets.single.weight, 80);
    HiveService.readTrainingGraph(ownerId: null).validate();
  });

  group('deleting a block on local-only data', () {
    late TrainingBlock keep;
    late TrainingBlock target;
    late TrainingWeek targetWeek;

    setUp(() async {
      await HiveService.putPlanRaw(
        WorkoutPlan(id: 'plan', name: 'Push', exercises: [], splitId: splitId),
      );
      keep = await repository.createBlock(
        splitId: splitId,
        name: 'Keep',
        weekCount: 3,
      );
      target = await repository.createBlock(
        splitId: splitId,
        name: 'Target',
        weekCount: 4,
      );
      await repository.appendWeek(splitId, target.id);
      targetWeek = repository.weeksForBlock(splitId, target.id).first;
      // The plan sits in the kept block.
      final week = repository.weeksForBlock(splitId, keep.id).first;
      await HiveService.putWorkoutProgressRaw(
        WorkoutProgress(
          id: workoutProgressId(splitId, 'plan'),
          splitId: splitId,
          planId: 'plan',
          activeWeekId: week.id,
          availableWeekIds: [week.id],
          state: WorkoutProgressState.ready,
          revision: 'rev',
        ),
      );
    });

    String snapshot() => jsonEncode({
      'blocks':
          HiveService.getAllTrainingBlocksRaw().map((b) => b.toJson()).toList(),
      'weeks':
          HiveService.getAllTrainingWeeksRaw().map((w) => w.toJson()).toList(),
      'dirty': [
        ...HiveService.getAllTrainingBlocksRaw().map((b) => b.dirty),
        ...HiveService.getAllTrainingWeeksRaw().map((w) => w.dirty),
      ],
    });

    test(
      'tombstones the block and its weeks and leaves the rest alone',
      () async {
        final others = {
          for (final b in HiveService.getAllTrainingBlocksRaw())
            if (b.id != target.id) b.id: jsonEncode(b.toJson()),
        };
        await repository.deleteBlock(splitId: splitId, blockId: target.id);
        final gone = HiveService.getTrainingBlockById(target.id)!;
        expect(gone.deletedAt, isNotNull);
        expect(gone.dirty, isTrue);
        expect(gone.position, target.position);
        final weeks = HiveService.getAllTrainingWeeksRaw().where(
          (w) => w.blockId == target.id,
        );
        expect(weeks, hasLength(2));
        for (final w in weeks) {
          expect(w.deletedAt, isNotNull);
          expect(w.dirty, isTrue);
        }
        expect(
          repository.blocksForSplit(splitId).map((b) => b.id),
          contains(keep.id),
        );
        expect(
          repository.blocksForSplit(splitId).map((b) => b.id),
          isNot(contains(target.id)),
        );
        expect(repository.weeksForBlock(splitId, target.id), isEmpty);
        for (final entry in others.entries) {
          expect(
            jsonEncode(HiveService.getTrainingBlockById(entry.key)!.toJson()),
            entry.value,
          );
        }
        expect(
          HiveService.readTrainingGraph(ownerId: null).validate,
          returnsNormally,
        );
      },
    );

    test(
      'is refused while a workout is in it, leaving data untouched',
      () async {
        await HiveService.putSessionRaw(
          WorkoutSession(
            id: 'log',
            date: now,
            planName: 'Push',
            planId: 'plan',
            splitId: splitId,
            trainingWeekId: targetWeek.id,
            weekNumber: targetWeek.number,
            isCompleted: false,
            exercises: [],
          ),
        );
        final before = snapshot();
        await expectLater(
          repository.deleteBlock(splitId: splitId, blockId: target.id),
          throwsA(
            isA<TrainingBlockDeletionException>().having(
              (e) => e.blocker,
              'blocker',
              BlockDeletionBlocker.hasWorkouts,
            ),
          ),
        );
        expect(snapshot(), before);
      },
    );
  });
}
