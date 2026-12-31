import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/sample_data_seeder.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';

const owner = '00000000-0000-4000-8000-000000000021';
const splitId = '00000000-0000-4000-8000-000000000022';
const otherSplitId = '00000000-0000-4000-8000-000000000023';
final stamp = DateTime.utc(2026, 1, 1);

void main() {
  group('seeding storage', () {
    final storage = HiveTestHarness();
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
      for (final (id, name) in [(splitId, 'Main'), (otherSplitId, 'Other')]) {
        await HiveService.putSplitRaw(
          Split(
            id: id,
            name: name,
            createdAt: stamp,
            userId: owner,
            updatedAt: stamp,
          ),
        );
      }
      await HiveService.putPlanRaw(
        WorkoutPlan(
          id: 'kept',
          name: 'Kept',
          exercises: [],
          splitId: otherSplitId,
          userId: owner,
          updatedAt: stamp,
        ),
      );
      await TrainingBlockMigration().normalize(ownerId: owner);
    });
    tearDown(storage.close);

    test(
      'replaces only the active split, and a second time replaces the first',
      () async {
        final otherBlock =
            HiveService.blocksForSplit(otherSplitId).single.toJson();
        await SampleDataSeeder.seedSampleData(splitId: splitId);
        await SampleDataSeeder.seedSampleData(splitId: splitId);

        HiveService.readTrainingGraph(ownerId: owner).validate();
        expect(
          HiveService.blocksForSplit(otherSplitId).single.toJson(),
          otherBlock,
        );
        expect(HiveService.getPlans(splitId: otherSplitId).map((p) => p.id), [
          'kept',
        ]);

        final plans = HiveService.getPlans(splitId: splitId);
        final sessions = HiveService.getSessions(splitId: splitId);
        final blocks = HiveService.blocksForSplit(splitId);
        // Re-seeding leaves exactly one live sample.
        expect(plans, hasLength(4));
        expect(blocks, hasLength(2));
        expect(
          sessions.map((s) => s.planId).toSet(),
          plans.map((p) => p.id).toSet(),
        );
        expect(
          HiveService.getAllSessionsRaw().where(
            (s) => s.splitId == splitId && s.deletedAt != null,
          ),
          hasLength(sessions.length),
        );
        expect(
          [...plans, ...sessions].every(
            (r) =>
                (r as dynamic).dirty == true && (r as dynamic).userId == owner,
          ),
          isTrue,
        );
      },
    );
  });
}
