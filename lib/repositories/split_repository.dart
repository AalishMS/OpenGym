import '../models/split.dart';
import '../models/split_preference.dart';
import '../services/hive_service.dart';
import '../services/sync_service.dart';
import '../services/training_block_migration.dart';
import '../services/training_block_restore.dart';

class SplitRepository {
  List<Split> getSplits() => HiveService.getSplits();

  /// [owner]'s active-split choice; null [owner] is the device with no
  /// account.
  SplitPreference? getPreference(String? owner) =>
      HiveService.getSplitPreference(HiveService.preferenceKey(owner));

  Future<void> upsertSplit(Split split) =>
      SyncService.instance.runExclusiveLocalMutation(() async {
        if (HiveService.getSplitById(split.id) != null) {
          await HiveService.upsertSplit(split);
          return;
        }
        await TrainingBlockRestore().recover(ownerId: split.userId);
        await HiveService.recoverTrainingOperations(ownerId: split.userId);
        final before = HiveService.readTrainingGraph(ownerId: split.userId);
        final stored = before.isOwned ? before : before.ownedBy(split.userId);
        final graph = TrainingBlockMigration.prepareGraph(
          rescue: TrainingBlockMigration.rescueAvailableFor(split.userId),
          stored
              .copyWith(splits: [...stored.splits, split])
              .ensureNewStructure(split.id),
        );
        await TrainingBlockRestore().addUnderGate(before: before, graph: graph);
      });

  Future<void> setActive(String? owner, String splitId) =>
      HiveService.setActiveSplit(owner, splitId);

  Future<void> deleteSplit({
    required String? userId,
    required String splitId,
    required String replacementSplitId,
  }) => HiveService.softDeleteSplit(
    userId: userId,
    splitId: splitId,
    replacementSplitId: replacementSplitId,
  );

  int getPlanCount(String splitId) =>
      HiveService.getPlans(splitId: splitId).length;

  int getSessionCount(String splitId) =>
      HiveService.getSessions(splitId: splitId).length;
}
