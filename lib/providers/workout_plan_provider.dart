import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/workout_plan.dart';
import '../services/hive_service.dart';
import '../services/sync_service.dart';
import 'split_provider.dart';

/// Thrown by [WorkoutPlanProvider.saveEdit] when the stored plan is no longer
/// the one the edit started from: a sync brought another device's version, or
/// its deletion, while the plan was being edited.
class PlanChangedElsewhere implements Exception {
  const PlanChangedElsewhere(this.stored);

  /// The plan as it is stored now, or null when it was deleted.
  final WorkoutPlan? stored;
}

class WorkoutPlanProvider with ChangeNotifier {
  final SplitProvider? _splitProvider;
  List<WorkoutPlan> _plans = [];

  List<WorkoutPlan> get plans => _plans;

  WorkoutPlanProvider([this._splitProvider]) {
    _splitProvider?.addListener(loadPlans);
    loadPlans();
  }

  void loadPlans() {
    final splitId = _splitProvider?.activeSplitId;
    _plans =
        splitId == null
            ? HiveService.getPlans()
            : HiveService.getPlans(splitId: splitId);
    notifyListeners();
  }

  Future<void> addPlan(WorkoutPlan plan, {String? startingWeekId}) async {
    if (_splitProvider != null) plan.splitId ??= _requireActiveSplit();
    await HiveService.createPlan(plan, startingWeekId: startingWeekId);
    loadPlans();
    SyncService.instance.scheduleSync();
  }

  Future<void> updatePlan(WorkoutPlan plan) async {
    if (_splitProvider != null) plan.splitId ??= _requireActiveSplit();
    await HiveService.upsertPlan(plan);
    loadPlans();
    SyncService.instance.scheduleSync();
  }

  /// Saves an edit of a stored plan whose [editedContent] was [basedOn] when
  /// the edit began. Only what the plan editor edits is written; the plan's
  /// place in the list and its block programs stay as stored. Throws
  /// [PlanChangedElsewhere], writing nothing, when the stored plan's content
  /// is no longer [basedOn].
  Future<void> saveEdit(WorkoutPlan plan, {required String basedOn}) async {
    await HiveService.upsertPlan(
      plan,
      onto: (plan, stored) {
        if (stored == null) return plan; // Nothing to write over.
        if (stored.deletedAt != null) throw const PlanChangedElsewhere(null);
        if (editedContent(stored) != basedOn) {
          throw PlanChangedElsewhere(stored);
        }
        return stored.copyWith(
          name: plan.name,
          planColor: plan.planColor,
          exercises: plan.exercises,
        );
      },
    );
    loadPlans();
    SyncService.instance.scheduleSync();
  }

  /// What the plan editor can change about [plan], for telling whether two
  /// versions of it differ there.
  static String editedContent(WorkoutPlan plan) => jsonEncode({
    'name': plan.name,
    'planColor': plan.planColor,
    'exercises': [for (final exercise in plan.exercises) exercise.toJson()],
  });

  /// Changes only the colour of the stored plan.
  Future<void> setPlanColor(String id, int? color) async {
    await HiveService.editPlan(
      id,
      (stored) => stored.copyWith(planColor: color),
    );
    loadPlans();
    SyncService.instance.scheduleSync();
  }

  Future<void> reorderPlans(int oldIndex, int newIndex) async {
    if (oldIndex == newIndex) return;
    final reordered = List<WorkoutPlan>.of(_plans);
    final moved = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, moved);
    // Shown at once. The save waits for a running sync, which may bring newer
    // plans, so it is given the order alone.
    _plans = [
      for (final (index, plan) in reordered.indexed)
        plan.copyWith(position: index),
    ];
    notifyListeners();
    try {
      await SyncService.instance.runExclusiveLocalMutation(
        () => HiveService.savePlanOrder([for (final p in reordered) p.id!]),
      );
      SyncService.instance.scheduleSync();
    } finally {
      loadPlans();
    }
  }

  Future<void> deletePlan(String id) async {
    await HiveService.softDeletePlan(id);
    loadPlans();
    SyncService.instance.scheduleSync();
  }

  String _requireActiveSplit() {
    final splitId = _splitProvider?.activeSplitId;
    if (splitId == null) throw StateError('No active split is available.');
    return splitId;
  }

  @override
  void dispose() {
    _splitProvider?.removeListener(loadPlans);
    super.dispose();
  }
}
