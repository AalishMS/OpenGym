import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_progress.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/workout_progression_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';

void main() {
  final storage = HiveTestHarness();
  final now = DateTime.utc(2026, 11, 1, 12);
  const splitId = 'split';
  late TrainingBlockRepository repo;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await storage.open(includeSplits: true);
    await HiveService.putSplitRaw(
      Split(id: splitId, name: 'Training', userId: 'owner', createdAt: now),
    );
    await HiveService.putPlanRaw(
      WorkoutPlan(
        id: 'push',
        name: 'Push',
        exercises: [],
        splitId: splitId,
        userId: 'owner',
      ),
    );
    await TrainingBlockMigration().normalize(ownerId: 'owner');
    repo = TrainingBlockRepository(ownerId: () => 'owner');
  });
  tearDown(storage.close);

  Future<TrainingBlock> newBlock({String name = 'Strength', int weeks = 3}) =>
      repo.createBlock(splitId: splitId, name: name, weekCount: weeks);
  TrainingBlock stored(String id) => HiveService.getTrainingBlockById(id)!;

  group('updateBlock', () {
    test('a rename leaves a length another device set untouched, count and '
        'clock', () async {
      final block = await newBlock(weeks: 6);
      final clock = DateTime.utc(2026, 11, 5, 9);
      await HiveService.putTrainingBlockRaw(
        stored(
          block.id,
        ).copyWith(plannedWeekCount: 8, plannedWeekCountUpdatedAt: clock),
      );
      await repo.updateBlock(
        splitId: splitId,
        blockId: block.id,
        name: ' Power ',
      );
      expect(stored(block.id).name, 'Power');
      expect(stored(block.id).plannedWeekCount, 8);
      expect(stored(block.id).plannedWeekCountUpdatedAt, clock);
      expect(stored(block.id).dirty, isTrue);
    });

    test(
      'renames and extends in one write, without allocating weeks',
      () async {
        final block = await newBlock(weeks: 2);
        await repo.updateBlock(
          splitId: splitId,
          blockId: block.id,
          name: 'Hypertrophy',
          weekCount: 5,
        );
        expect(stored(block.id).name, 'Hypertrophy');
        expect(stored(block.id).plannedWeekCount, 5);
        expect(repo.weeksForBlock(splitId, block.id), hasLength(1));
      },
    );

    test('without lifecycle support shrinking is rejected and leaves the block '
        'alone', () async {
      final block = await newBlock(weeks: 4);
      await expectLater(
        repo.updateBlock(
          splitId: splitId,
          blockId: block.id,
          name: 'Smaller',
          weekCount: 3,
        ),
        throwsArgumentError,
      );
      expect(stored(block.id).name, 'Strength');
      expect(stored(block.id).plannedWeekCount, 4);
    });

    test('a block already past 52 can be renamed at its length only', () async {
      final block = await newBlock(weeks: 52);
      // Weeks appended as the block is trained can carry it past the cap.
      final long = stored(block.id).copyWith(plannedWeekCount: 60);
      await HiveService.putTrainingBlockRaw(long);
      await repo.updateBlock(
        splitId: splitId,
        blockId: block.id,
        name: 'Long',
        weekCount: 60,
      );
      expect(stored(block.id).name, 'Long');
      await expectLater(
        repo.updateBlock(
          splitId: splitId,
          blockId: block.id,
          name: 'Long',
          weekCount: 61,
        ),
        throwsArgumentError,
      );
    });

    test('rejects invalid names and unknown blocks', () async {
      final block = await newBlock();
      await expectLater(
        repo.updateBlock(
          splitId: splitId,
          blockId: block.id,
          name: '  ',
          weekCount: 3,
        ),
        throwsA(anything),
      );
      await expectLater(
        repo.updateBlock(
          splitId: splitId,
          blockId: 'missing',
          name: 'X',
          weekCount: 3,
        ),
        throwsStateError,
      );
    });
  });

  group('shortening with lifecycle support', () {
    late TrainingBlockRepository lifecycle;
    setUp(() {
      lifecycle = TrainingBlockRepository(
        ownerId: () => 'owner',
        lifecycleAvailable: (_) => true,
      );
    });

    Future<TrainingBlock> shorten(TrainingBlock block, int count) =>
        lifecycle.updateBlock(
          splitId: splitId,
          blockId: block.id,
          name: block.name,
          weekCount: count,
        );

    test('a block never shortens past an unfinished workout', () async {
      final block = await newBlock(weeks: 6);
      for (var n = 2; n <= 4; n++) {
        await repo.appendWeek(splitId, block.id);
      }
      final week4 = repo.weeksForBlock(splitId, block.id).last;
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: 'log',
          date: now,
          planName: 'Push',
          planId: 'push',
          splitId: splitId,
          userId: 'owner',
          weekNumber: 4,
          trainingWeekId: week4.id,
          isCompleted: false,
          exercises: [],
        ),
      );
      // Only the workout holds the length now.
      await HiveService.putTrainingWeekRaw(
        week4.copyWith(deletedAt: now, updatedAt: now, dirty: true),
      );
      expect(lifecycle.minimumWeekCount(splitId, block.id), 4);
      await expectLater(shorten(block, 3), throwsArgumentError);
      expect((await shorten(block, 4)).plannedWeekCount, 4);
    });

    test(
      'an unused block shortens to its allocated weeks and stamps the clock',
      () async {
        SyncService.instance.setNegotiatedSchema('owner', 4);
        addTearDown(SyncService.instance.forgetNegotiatedSchemas);
        final block = await newBlock(weeks: 6);
        expect(lifecycle.lifecycleAvailable, isTrue);
        expect(lifecycle.minimumWeekCount(splitId, block.id), 1);
        final before = stored(block.id).plannedWeekCountUpdatedAt!;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        final shorter = await shorten(block, 2);
        expect(shorter.plannedWeekCount, 2);
        expect(
          stored(block.id).plannedWeekCountUpdatedAt!.isAfter(before),
          isTrue,
        );
        expect(stored(block.id).dirty, isTrue);
        expect(repo.weeksForBlock(splitId, block.id), hasLength(1));
        // And it can be lengthened again afterwards.
        expect((await shorten(block, 5)).plannedWeekCount, 5);
      },
    );

    test(
      'below schema 4 no writer stamps a clock or carries one forward',
      () async {
        // Created while the account was known to be at 4.
        SyncService.instance.setNegotiatedSchema('owner', 4);
        addTearDown(SyncService.instance.forgetNegotiatedSchemas);
        final block = await newBlock(weeks: 3);
        expect(stored(block.id).plannedWeekCountUpdatedAt, isNotNull);
        SyncService.instance.setNegotiatedSchema('owner', 3);
        await repo.updateBlock(
          splitId: splitId,
          blockId: block.id,
          name: block.name,
          weekCount: 5,
        );
        expect(stored(block.id).plannedWeekCount, 5);
        expect(stored(block.id).plannedWeekCountUpdatedAt, isNull);
        await repo.appendWeek(splitId, block.id);
        await repo.appendWeek(splitId, block.id);
        await repo.appendWeek(splitId, block.id);
        await repo.appendWeek(splitId, block.id);
        expect(stored(block.id).plannedWeekCountUpdatedAt, isNull);
        final fresh = await newBlock(weeks: 2);
        expect(stored(fresh.id).plannedWeekCountUpdatedAt, isNull);
      },
    );
  });

  test(
    'extending a block lets a plan waiting at its boundary continue into the '
    'next week of the same block',
    () async {
      final block = await newBlock(name: 'Strength', weeks: 1);
      final first = repo.weeksForBlock(splitId, block.id).single;
      await HiveService.putWorkoutProgressRaw(
        repo
            .progressForPlan(splitId, 'push')!
            .copyWith(
              activeWeekId: first.id,
              availableWeekIds: [first.id],
              state: WorkoutProgressState.awaitingBoundary,
            ),
      );
      final service = WorkoutProgressionService(
        ownerId: () => 'owner',
        clock: () => now,
      );
      // Waiting at the end of a one-week block.
      expect(
        HiveService.readTrainingGraph(ownerId: 'owner').validate,
        returnsNormally,
      );

      await repo.updateBlock(
        splitId: splitId,
        blockId: block.id,
        name: 'Strength',
        weekCount: 3,
      );

      // Stored progress is untouched: the state is a record, not derived from
      // the block length, so no replay or reconcile is needed.
      final waiting = repo.progressForPlan(splitId, 'push')!;
      expect(waiting.state, WorkoutProgressState.awaitingBoundary);
      await service.replay();
      expect(repo.progressForPlan(splitId, 'push')!.revision, waiting.revision);
      expect(
        HiveService.readTrainingGraph(ownerId: 'owner').validate,
        returnsNormally,
      );
      // No week row exists yet, so the boundary sheet offers "Add week".
      expect(repo.weeksForBlock(splitId, block.id), hasLength(1));

      final week = await service.extendBoundary(
        planId: 'push',
        expectedRevision: waiting.revision,
      );
      expect(week.blockId, block.id);
      expect(week.number, 2);
      final moved = repo.progressForPlan(splitId, 'push')!;
      expect(moved.state, WorkoutProgressState.ready);
      expect(moved.activeWeekId, week.id);
      expect(stored(block.id).plannedWeekCount, 3);
      expect(
        HiveService.readTrainingGraph(ownerId: 'owner').validate,
        returnsNormally,
      );
    },
  );
}
