import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_progress.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/workout_progression_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';

/// A fresh install's default split is bootstrapped with a one-week Block 1
/// before it has any plan. Its first plan gives that block the default
/// length, so the first logged workout moves on to Week 2 instead of asking
/// where the block goes next.
void main() {
  final storage = HiveTestHarness();
  final now = DateTime.utc(2026, 12, 1, 9);
  late String splitId;
  late TrainingBlockRepository repo;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // The plan provider's split provider asks Supabase who is signed in.
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
    );
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await storage.open(includeSplits: true);
    // What startup does on a device with no account.
    await HiveService.ensureOfflineSplitWorkspace();
    await TrainingBlockMigration().normalize(ownerId: null);
    splitId = HiveService.getSplits().single.id;
    repo = TrainingBlockRepository(ownerId: () => null);
  });
  tearDown(storage.close);

  WorkoutPlan plan(String id) => WorkoutPlan(
    id: id,
    name: id,
    exercises: [ExerciseTemplate(name: 'Squat', sets: 1)],
  );

  TrainingBlock onlyBlock() => repo.blocksForSplit(splitId).single;

  /// Saves [id] the way the plan editor's New plan does: through the plan
  /// provider, starting at the first week of the first block.
  Future<void> saveFromEditor(String id) async {
    final block = repo.blocksForSplit(splitId).first;
    final start = HiveService.weeksForBlock(splitId, block.id).first.id;
    final splits = SplitProvider(userIdProvider: () => null);
    final plans = WorkoutPlanProvider(splits);
    await plans.addPlan(plan(id), startingWeekId: start);
    plans.dispose();
    splits.dispose();
  }

  Future<void> logActiveWeek(String planId) async {
    final progress = repo.progressForPlan(splitId, planId)!;
    final week = HiveService.getTrainingWeekById(progress.activeWeekId)!;
    final id = '$planId-${week.number}';
    await HiveService.putSessionRaw(
      WorkoutSession(
        id: id,
        planId: planId,
        planName: planId,
        splitId: splitId,
        trainingWeekId: week.id,
        weekNumber: week.number,
        date: now,
        isCompleted: false,
        startedAt: now.subtract(const Duration(minutes: 30)),
        durationSeconds: 1800,
        exercises: [],
      ),
    );
    await WorkoutProgressionService(ownerId: () => null).complete(id);
  }

  test('the bootstrap Block 1 starts one week long', () {
    expect(onlyBlock().name, 'Block 1');
    expect(onlyBlock().plannedWeekCount, 1);
    expect(onlyBlock().plannedWeekCountUpdatedAt, isNull);
  });

  test('the first plan from the editor gets a four-week block and Week 1 moves '
      'on to Week 2 without a boundary', () async {
    final before = onlyBlock();
    await saveFromEditor('upper');

    final block = onlyBlock();
    expect(block.id, before.id);
    expect(block.plannedWeekCount, kDefaultBlockWeeks);
    // A length changed here: its own clock, and sync sends it.
    expect(block.plannedWeekCountUpdatedAt, isNotNull);
    expect(block.updatedAt, isNotNull);
    expect(block.dirty, isTrue);
    // Only Week 1 is allocated.
    expect(HiveService.weeksForBlock(splitId, block.id), hasLength(1));

    await logActiveWeek('upper');
    final progress = repo.progressForPlan(splitId, 'upper')!;
    expect(progress.state, WorkoutProgressState.ready);
    expect(HiveService.getTrainingWeekById(progress.activeWeekId)!.number, 2);
  });

  test('a later plan leaves the block length alone', () async {
    await saveFromEditor('upper');
    final first = onlyBlock();
    await saveFromEditor('lower');
    final block = onlyBlock();
    expect(block.plannedWeekCount, kDefaultBlockWeeks);
    expect(block.plannedWeekCountUpdatedAt, first.plannedWeekCountUpdatedAt);
  });

  test('an existing split with a plan keeps its one-week block', () async {
    // An install from before: the plan was there when Block 1 was made.
    await storage.close();
    await storage.open(includeSplits: true);
    await HiveService.ensureOfflineSplitWorkspace();
    splitId = HiveService.getSplits().single.id;
    await HiveService.putPlanRaw(plan('old')..splitId = splitId);
    await TrainingBlockMigration().normalize(ownerId: null);
    expect(onlyBlock().plannedWeekCount, 1);

    await saveFromEditor('new');
    expect(onlyBlock().plannedWeekCount, 1);
    expect(onlyBlock().plannedWeekCountUpdatedAt, isNull);
  });

  test('a length the user chose before the first plan is kept', () async {
    final block = onlyBlock();
    await repo.updateBlock(
      splitId: splitId,
      blockId: block.id,
      name: block.name,
      weekCount: 2,
    );
    await saveFromEditor('upper');
    expect(onlyBlock().plannedWeekCount, 2);
  });

  test('a renamed bootstrap block is no longer untouched', () async {
    final block = onlyBlock();
    await repo.updateBlock(
      splitId: splitId,
      blockId: block.id,
      name: 'Base',
      weekCount: 1,
    );
    await saveFromEditor('upper');
    expect(onlyBlock().plannedWeekCount, 1);
  });
}
