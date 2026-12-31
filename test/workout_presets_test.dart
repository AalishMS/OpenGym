import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/data/exercise_library.dart';
import 'package:gymapp/data/workout_presets.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/split_preference.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_progress.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/repositories/split_repository.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/split_install_target.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/workout_preset_installer.dart';
import 'package:gymapp/utils/split_identity.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';

void main() {
  final hiveHarness = HiveTestHarness();
  const userId = 'preset-user';

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
    );
    await hiveHarness.open(includeSplits: true);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await HiveService.clearTrainingData();
    await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
    await Hive.box<Split>(HiveService.splitsBox).clear();
    await Hive.box<SplitPreference>(HiveService.splitPreferencesBox).clear();
  });

  tearDownAll(() async {
    await hiveHarness.close();
  });

  test('every preset has valid days, colours, exercises and set targets', () {
    expect(
      workoutPresets.map((preset) => preset.id).toSet(),
      hasLength(workoutPresets.length),
    );
    final library = ExerciseLibrary.allExercises.toSet();
    for (final preset in workoutPresets) {
      expect(preset.installName.length, lessThanOrEqualTo(24));
      expect(preset.blockWeeks, inInclusiveRange(1, kMaxBlockWeeks));
      for (final slot in preset.scheduleSlots.whereType<int>()) {
        expect(slot, inInclusiveRange(0, preset.plans.length - 1));
      }
      for (final plan in preset.plans) {
        expect(plan.colorSlot, inInclusiveRange(0, 9));
        for (final exercise in plan.exercises) {
          expect(library, contains(exercise.name));
          expect(exercise.seedReps, isNotEmpty);
          final template = exercise.toTemplate();
          expect(template.sets, exercise.seedReps.length);
          expect(template.setTargets, hasLength(template.sets));
          expect(
            template.setTargets!.every((target) => target.weight == 0),
            isTrue,
          );
        }
      }
    }
  });

  test(
    'positioned plans sort before legacy plans regardless of arrival order',
    () async {
      for (final (id, position) in [
        ('late', 2),
        ('legacy-a', null),
        ('first', 0),
        ('legacy-b', null),
        ('middle', 1),
      ]) {
        await HiveService.putPlanRaw(
          WorkoutPlan(
            id: id,
            splitId: 's',
            name: id,
            position: position,
            exercises: [],
          ),
        );
      }

      expect(HiveService.getPlans(splitId: 's').map((plan) => plan.id), [
        'first',
        'middle',
        'late',
        'legacy-a',
        'legacy-b',
      ]);
    },
  );

  test('installation reuses only untouched deterministic My Split', () async {
    final defaultId = await _seedDefault(userId);
    final result = await const WorkoutPresetInstaller().install(
      preset: _preset('HYP-FB-3'),
      userId: userId,
      maxSplits: 5,
    );

    expect(result.splitId, defaultId);
    expect(result.reusedDefaultSplit, isTrue);
    expect(HiveService.getSplits().single.name, 'Full body hypertrophy');
    expect(HiveService.getSplits().single.dirty, isTrue);
    expect(HiveService.getSplitPreference(userId)?.activeSplitId, defaultId);
    expect(HiveService.getSplitPreference(userId)?.dirty, isTrue);
    final plans = HiveService.getPlans(splitId: defaultId);
    expect(plans.map((plan) => plan.position), [0, 1, 2]);
    expect(plans.every((plan) => plan.dirty == true), isTrue);
    final block = HiveService.blocksForSplit(defaultId).single;
    expect(block.name, 'Block 1');
    final week = HiveService.weeksForBlock(defaultId, block.id).single;
    expect(week.number, 1);
    expect(HiveService.getAllWorkoutProgressRaw(), hasLength(plans.length));
    expect(
      HiveService.getAllWorkoutProgressRaw().every(
        (p) =>
            p.userId == userId &&
            p.activeWeekId == week.id &&
            p.state == WorkoutProgressState.ready,
      ),
      isTrue,
    );
  });

  test('custom empty training structure prevents default reuse', () async {
    final id = await _seedDefault(userId);
    await TrainingBlockMigration().normalize(ownerId: userId);
    final repo = TrainingBlockRepository(ownerId: () => userId);
    final block = repo.blocksForSplit(id).single;
    await repo.renameBlock(id, block.id, 'Recovery');
    final result = await const WorkoutPresetInstaller().install(
      preset: _preset('STR-FB-3'),
      userId: userId,
      maxSplits: 5,
    );
    expect(result.reusedDefaultSplit, isFalse);
    expect(repo.blocksForSplit(id).single.name, 'Recovery');
  });

  test(
    'a new custom split and a plan into a block-less split start at four weeks',
    () async {
      final now = DateTime(2026);
      await SplitRepository().upsertSplit(
        Split(id: 'custom', name: 'Travel', userId: userId, createdAt: now),
      );
      expect(
        HiveService.blocksForSplit('custom').single.plannedWeekCount,
        kDefaultBlockWeeks,
      );
      await HiveService.putSplitRaw(
        Split(id: 'bare', name: 'Bare', userId: userId, createdAt: now),
      );
      await HiveService.createPlan(
        WorkoutPlan(
          id: 'bare-plan',
          splitId: 'bare',
          name: 'Push',
          exercises: [ExerciseTemplate(name: 'Squat', sets: 1)],
        ),
      );
      expect(
        HiveService.blocksForSplit('bare').single.plannedWeekCount,
        kDefaultBlockWeeks,
      );
    },
  );

  group('a preset sets its own block length', () {
    WorkoutPreset withWeeks(int weeks) {
      final base = _preset('HYP-FB-3');
      return WorkoutPreset(
        id: 'TEST-$weeks',
        version: base.version,
        name: base.name,
        installName: base.installName,
        goal: base.goal,
        splitStyle: base.splitStyle,
        bestFit: base.bestFit,
        duration: base.duration,
        summary: base.summary,
        schedule: base.schedule,
        scheduleSlots: base.scheduleSlots,
        plans: base.plans,
        blockWeeks: weeks,
      );
    }

    Future<int?> installed(WorkoutPreset preset) async {
      final result = await const WorkoutPresetInstaller().install(
        preset: preset,
        userId: userId,
        maxSplits: 5,
      );
      final block = HiveService.blocksForSplit(result.splitId).single;
      expect(block.name, 'Block 1');
      expect(HiveService.weeksForBlock(result.splitId, block.id), hasLength(1));
      HiveService.readTrainingGraph(ownerId: userId).validate();
      return block.plannedWeekCount;
    }

    // The deterministic default split, normalized, with a stored length.
    Future<void> seedDefaultBlock(int weeks) async {
      final id = await _seedDefault(userId);
      await TrainingBlockMigration().normalize(ownerId: userId);
      final block = HiveService.blocksForSplit(id).single;
      await HiveService.putTrainingBlockRaw(
        block.copyWith(plannedWeekCount: weeks),
      );
      expect(
        SplitInstallTarget.isUntouchedDefault(
          HiveService.getSplitById(id),
          userId,
        ),
        isTrue,
      );
    }

    for (final (stored, preset, expected) in [
      (null, 6, 6),
      (1, 3, 3),
      (4, 6, 6),
      (4, 3, 4),
    ]) {
      final onto = stored == null ? 'a new split' : 'a $stored-week default';
      test('$preset weeks onto $onto gives $expected', () async {
        if (stored != null) await seedDefaultBlock(stored);
        expect(await installed(withWeeks(preset)), expected);
      });
    }

    test('rejects a length outside 1 to $kMaxBlockWeeks', () async {
      for (final weeks in [0, -1, kMaxBlockWeeks + 1]) {
        await expectLater(
          const WorkoutPresetInstaller().install(
            preset: withWeeks(weeks),
            userId: userId,
            maxSplits: 5,
          ),
          throwsA(isA<FormatException>()),
          reason: '$weeks',
        );
      }
      expect(HiveService.getSplits(), isEmpty);
    });
  });

  test('an intentionally created empty split is preserved', () async {
    final now = DateTime(2026);
    final split = Split(
      id: 'custom',
      name: 'Travel',
      userId: userId,
      createdAt: now,
      updatedAt: now,
      dirty: false,
    );
    await HiveService.putSplitRaw(split);
    await HiveService.putSplitPreferenceRaw(
      SplitPreference(userId: userId, activeSplitId: split.id, dirty: false),
    );
    final result = await const WorkoutPresetInstaller().install(
      preset: _preset('STR-FB-3'),
      userId: userId,
      maxSplits: 5,
    );
    expect(result.reusedDefaultSplit, isFalse);
    expect(HiveService.getSplits().map((value) => value.name), [
      'Travel',
      'Full body strength',
    ]);
  });

  test(
    'five active splits block installation unless My Split is reusable',
    () async {
      final now = DateTime(2026);
      for (var index = 0; index < 5; index++) {
        await HiveService.putSplitRaw(
          Split(
            id: 'split-$index',
            name: 'Split $index',
            userId: userId,
            createdAt: now.add(Duration(days: index)),
          ),
        );
      }
      await HiveService.putSplitPreferenceRaw(
        SplitPreference(userId: userId, activeSplitId: 'split-0'),
      );
      await expectLater(
        const WorkoutPresetInstaller().install(
          preset: _preset('HYP-UL-4'),
          userId: userId,
          maxSplits: 5,
        ),
        throwsA(isA<StateError>()),
      );
      expect(HiveService.getSplits(), hasLength(5));
      expect(HiveService.getPlans(), isEmpty);
    },
  );

  test('duplicate install names receive a bounded suffix', () async {
    final now = DateTime(2026);
    for (final split in [
      Split(id: 'active', name: 'Travel', userId: userId, createdAt: now),
      Split(
        id: 'existing',
        name: 'Full body hypertrophy',
        userId: userId,
        createdAt: now.add(const Duration(days: 1)),
      ),
    ]) {
      await HiveService.putSplitRaw(split);
    }
    await HiveService.putSplitPreferenceRaw(
      SplitPreference(userId: userId, activeSplitId: 'active'),
    );
    final result = await const WorkoutPresetInstaller().install(
      preset: _preset('HYP-FB-3'),
      userId: userId,
      maxSplits: 5,
    );
    expect(result.splitName, 'Full body hypertroph (2)');
    expect(result.splitName.length, lessThanOrEqualTo(24));
  });

  for (final failureStage in PresetInstallStage.values) {
    test('rollback restores raw state after $failureStage failure', () async {
      final defaultId = await _seedDefault(userId);
      await TrainingBlockMigration().normalize(ownerId: userId);
      final originalBlock =
          HiveService.blocksForSplit(defaultId).single.toJson();
      final originalSplit = HiveService.getSplitById(defaultId)!;
      final originalPreference = HiveService.getSplitPreference(userId)!;
      final installer = WorkoutPresetInstaller(
        installHook: (stage) async {
          if (stage == failureStage) throw StateError('Injected failure');
        },
      );

      await expectLater(
        installer.install(
          preset: _preset('HYB-UL-4'),
          userId: userId,
          maxSplits: 5,
        ),
        throwsA(isA<StateError>()),
      );

      expect(HiveService.getPlans(), isEmpty);
      final restoredSplit = HiveService.getSplitById(defaultId)!;
      expect(restoredSplit.name, originalSplit.name);
      expect(restoredSplit.deletedAt, isNull);
      expect(restoredSplit.dirty, originalSplit.dirty);
      final restoredPreference = HiveService.getSplitPreference(userId)!;
      expect(
        restoredPreference.activeSplitId,
        originalPreference.activeSplitId,
      );
      expect(restoredPreference.dirty, originalPreference.dirty);
      expect(
        HiveService.blocksForSplit(defaultId).single.toJson(),
        originalBlock,
      );
    });
  }
}

WorkoutPreset _preset(String id) =>
    workoutPresets.firstWhere((preset) => preset.id == id);

Future<String> _seedDefault(String userId) async {
  final id = defaultSplitIdForUser(userId);
  final now = DateTime(2026);
  await HiveService.putSplitRaw(
    Split(
      id: id,
      name: 'My Split',
      userId: userId,
      createdAt: now,
      updatedAt: now,
      dirty: false,
    ),
  );
  await HiveService.putSplitPreferenceRaw(
    SplitPreference(
      userId: userId,
      activeSplitId: id,
      updatedAt: now,
      dirty: false,
    ),
  );
  return id;
}
