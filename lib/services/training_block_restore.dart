import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/split_preference.dart';
import '../models/training_block.dart';
import '../utils/training_block_identity.dart';
import 'exercise_catalog.dart';
import 'exercise_identity_migration.dart';
import 'hive_service.dart';
import 'recovery_ledger.dart';
import 'sync_service.dart';
import 'training_block_graph.dart';
import 'training_block_migration.dart';
import 'training_recovery_snapshots.dart';
import 'workout_progression_service.dart';

/// Fixed, validated replacement plus its original safety copy. Replaying a
/// pending replacement never allocates IDs or recomputes its intended values.
class TrainingBlockRestore {
  static final recoveryFailure = ValueNotifier<TrainingPreparationException?>(
    null,
  );
  static String? recoveryOwnerId;
  void _ready(String? owner) {
    if (recoveryFailure.value == null || recoveryOwnerId == owner) {
      recoveryFailure.value = null;
    }
  }

  final Future<void> Function(String phase)? onPhase;
  TrainingBlockRestore({this.onPhase});

  /// Explicit failures can undo a batch while its exclusive gate is held.
  /// A process death instead leaves the fixed desired graph for roll-forward.
  Future<void> rollbackUnderGate(String? ownerId) async {
    final payload = Map<String, dynamic>.from(
      jsonDecode(await TrainingRecoverySnapshots.read(snapshotPath(ownerId)))
          as Map,
    );
    if (payload['ownerId'] != ownerId) {
      throw StateError('Conflicting rollback owner.');
    }
    final original = TrainingBlockGraph.fromJson(
      Map<String, dynamic>.from(payload['original'] as Map),
    );
    await HiveService.clearAllPlans();
    await HiveService.clearAllSessions();
    await HiveService.clearSplitData();
    await HiveService.clearTrainingData();
    await ExerciseCatalog.clear();
    for (final d in original.exerciseDefinitions) {
      await ExerciseCatalog.put(d);
    }
    for (final row in original.splits) {
      await HiveService.putSplitRaw(row);
    }
    for (final row in original.blocks) {
      await HiveService.putTrainingBlockRaw(row);
    }
    for (final row in original.weeks) {
      await HiveService.putTrainingWeekRaw(row);
    }
    for (final row in original.plans) {
      await HiveService.putPlanRaw(row);
    }
    for (final row in original.sessions) {
      await HiveService.putSessionRaw(row);
    }
    for (final row in original.progress) {
      await HiveService.putWorkoutProgressRaw(row);
    }
    for (final dynamic row in payload['originalPreferences'] as List) {
      final value = Map<String, dynamic>.from(row as Map);
      await HiveService.putSplitPreferenceRaw(
        SplitPreference(
          userId: value['userId'] as String,
          activeSplitId: value['activeSplitId'] as String,
          updatedAt:
              value['updatedAt'] == null
                  ? null
                  : DateTime.parse(value['updatedAt'] as String),
          dirty: value['dirty'] as bool?,
        ),
      );
    }
    await Hive.box<dynamic>(
      HiveService.trainingOperationsBox,
    ).putAll(Map<String, dynamic>.from(payload['originalOperations'] as Map));
    await HiveService.flushAllWorkoutData();
    await RecoveryLedger.clearJournals(ownerId, [OwnerJournal.restore]);
    _ready(ownerId);
  }

  String _ownerKey(String? owner) =>
      owner == null ? 'offline' : Uri.encodeComponent(owner);
  String snapshotPath(String? owner) =>
      TrainingRecoverySnapshots.path('restore', _ownerKey(owner));

  /// Only known, owner-scoped recovery artifacts; never scan arbitrary files.
  Future<void> removeOwnerRecovery(String? ownerId) async {
    for (final path in [
      snapshotPath(ownerId),
      TrainingBlockMigration().snapshotPath(ownerId),
    ]) {
      for (final candidate in [path, '$path.pending']) {
        await TrainingRecoverySnapshots.remove(candidate);
      }
    }
    // The replacement's and the normalization's journals.
    await RecoveryLedger.clearJournals(ownerId);
    _ready(ownerId);
  }

  Future<void> replace({
    required TrainingBlockGraph graph,
    Map<String, dynamic> settings = const {},
    String? operationId,
    bool stampRecords = true,
  }) => SyncService.instance.runExclusiveLocalMutation(
    () => replaceUnderGate(
      graph: graph,
      settings: settings,
      operationId: operationId,
      stampRecords: stampRecords,
    ),
  );

  Future<void> replaceUnderGate({
    required TrainingBlockGraph graph,
    Map<String, dynamic> settings = const {},
    String? operationId,
    bool stampRecords = true,
  }) async {
    try {
      await _replaceUnderGate(
        graph: graph,
        settings: settings,
        operationId: operationId,
        stampRecords: stampRecords,
      );
      _ready(graph.ownerId);
    } catch (error) {
      if (await _pendingAfterFailure(graph.ownerId)) {
        recoveryOwnerId = graph.ownerId;
        recoveryFailure.value = TrainingPreparationException(
          error,
          safetySnapshotPath: snapshotPath(graph.ownerId),
        );
      }
      rethrow;
    }
  }

  static const _additionKey = 'addition';

  /// Saves a new plan or split. [before] is every row this device holds, read
  /// with nothing awaited since, and [graph] what
  /// [TrainingBlockMigration.prepareGraph] made of them with the new rows
  /// added. The caller holds the gate.
  ///
  /// Only the new rows are written, so this costs the same however long the
  /// history is, and no saved workout is touched. They go first into the
  /// `addition` intent: a save stopped part-way is finished by
  /// [recoverAddition]. A graph that also changes something already here is
  /// saved as a full replacement instead, with its safety copy.
  Future<void> addUnderGate({
    required TrainingBlockGraph before,
    required TrainingBlockGraph graph,
  }) async {
    final added = _additions(before, graph);
    if (added == null) {
      await replaceUnderGate(graph: graph, stampRecords: false);
      return;
    }
    graph.validate();
    final owner = graph.ownerId;
    final cachedOwner = await RecoveryLedger.cacheOwner();
    if (cachedOwner != null && cachedOwner != owner) {
      throw StateError('The account changed before saving.');
    }
    final operations = Hive.box<dynamic>(HiveService.trainingOperationsBox);
    try {
      await operations.put(_additionKey, {
        'ownerId': owner,
        'rows': jsonEncode(added.toJson()),
      });
      await operations.flush();
      await onPhase?.call('addition');
      await recoverAddition(ownerId: owner);
    } catch (error) {
      // Some of the rows may be saved without the others, so the owner's data
      // waits for the rest, as after a failed replacement.
      if (operations.containsKey(_additionKey)) {
        final copy = await _copyForExport(owner);
        recoveryOwnerId = owner;
        recoveryFailure.value = TrainingPreparationException(
          error,
          safetySnapshotPath: copy,
        );
      }
      rethrow;
    }
  }

  /// Finishes an [addUnderGate] that was stopped. It writes only the rows
  /// still missing, so one changed or deleted since stays as it is.
  Future<void> recoverAddition({required String? ownerId}) async {
    final operations = Hive.box<dynamic>(HiveService.trainingOperationsBox);
    final raw = operations.get(_additionKey);
    if (raw == null) return;
    final intent = Map<String, dynamic>.from(raw as Map);
    if (intent['ownerId'] != ownerId) {
      throw StateError('A pending addition belongs to another account.');
    }
    final rows = TrainingBlockGraph.fromJson(
      Map<String, dynamic>.from(jsonDecode(intent['rows'] as String) as Map),
    );
    for (final row in rows.exerciseDefinitions) {
      if (ExerciseCatalog.getById(row.id) == null) {
        await ExerciseCatalog.put(row);
      }
    }
    for (final row in rows.splits) {
      if (HiveService.getSplitById(row.id) == null) {
        await HiveService.putSplitRaw(row);
      }
    }
    for (final row in rows.blocks) {
      final held = HiveService.getTrainingBlockById(row.id);
      if (held == null || _onlyLonger(held, row)) {
        await HiveService.putTrainingBlockRaw(row);
      }
    }
    for (final row in rows.weeks) {
      if (HiveService.getTrainingWeekById(row.id) == null) {
        await HiveService.putTrainingWeekRaw(row);
      }
    }
    await onPhase?.call('parents');
    for (final row in rows.plans) {
      if (HiveService.getPlanById(row.id!) == null) {
        await HiveService.putPlanRaw(row);
      }
    }
    await onPhase?.call('plans');
    for (final row in rows.progress) {
      if (HiveService.getWorkoutProgressById(row.id) == null) {
        await HiveService.putWorkoutProgressRaw(row);
      }
    }
    await HiveService.flushAllWorkoutData();
    await onPhase?.call('progress');
    await operations.delete(_additionKey);
    await operations.flush();
    _ready(ownerId);
  }

  /// The rows of [graph] that [before] doesn't have, or null when [graph] does
  /// more than add to it. A row the preparation left alone is the same object
  /// in both. A split's first plan also makes its first block longer.
  static TrainingBlockGraph? _additions(
    TrainingBlockGraph before,
    TrainingBlockGraph graph,
  ) {
    var onlyAdds = true;
    List<T> added<T>(
      List<T> held,
      List<T> next,
      String? Function(T row) id, {
      bool Function(T held, T next)? mayChange,
    }) {
      final left = {for (final row in held) id(row): row};
      final rows = <T>[];
      for (final row in next) {
        final was = left.remove(id(row));
        if (identical(was, row)) continue;
        if (was != null && !(mayChange?.call(was, row) ?? false)) {
          onlyAdds = false;
        }
        rows.add(row);
      }
      if (left.isNotEmpty) onlyAdds = false;
      return rows;
    }

    final result = TrainingBlockGraph(
      ownerId: graph.ownerId,
      exerciseDefinitions: added(
        before.exerciseDefinitions,
        graph.exerciseDefinitions,
        (r) => r.id,
      ),
      splits: added(before.splits, graph.splits, (r) => r.id),
      blocks: added(
        before.blocks,
        graph.blocks,
        (r) => r.id,
        mayChange: _onlyLonger,
      ),
      weeks: added(before.weeks, graph.weeks, (r) => r.id),
      plans: added(before.plans, graph.plans, (r) => r.id),
      sessions: added(before.sessions, graph.sessions, (r) => r.id),
      progress: added(before.progress, graph.progress, (r) => r.id),
    );
    return onlyAdds && result.sessions.isEmpty ? result : null;
  }

  /// Whether [next] is [held] with a longer planned length and nothing else.
  static bool _onlyLonger(TrainingBlock held, TrainingBlock next) =>
      held.deletedAt == null &&
      next.deletedAt == null &&
      (next.plannedWeekCount ?? 0) > (held.plannedWeekCount ?? 0) &&
      mapEquals(
        held
            .copyWith(
              plannedWeekCount: next.plannedWeekCount,
              plannedWeekCountUpdatedAt: next.plannedWeekCountUpdatedAt,
              updatedAt: next.updatedAt,
            )
            .toJson(),
        next.toJson(),
      );

  /// Everything [owner] has here, saved where the recovery screen exports from.
  Future<String?> _copyForExport(String? owner) async {
    try {
      final path = snapshotPath(owner);
      await TrainingRecoverySnapshots.write(
        path,
        jsonEncode(HiveService.readTrainingGraph(ownerId: owner).toJson()),
      );
      return path;
    } catch (_) {
      return null;
    }
  }

  /// Whether a failed replacement left its journal, so its owner's data
  /// waits for recovery. A ledger that can't be read counts as pending.
  static Future<bool> _pendingAfterFailure(String? owner) async {
    try {
      return await RecoveryLedger.hasJournal(OwnerJournal.restore, owner);
    } on Object {
      return true;
    }
  }

  Future<void> _replaceUnderGate({
    required TrainingBlockGraph graph,
    required Map<String, dynamic> settings,
    required String? operationId,
    required bool stampRecords,
  }) async {
    graph = ExerciseIdentityMigration.prepare(graph);
    graph.validate();
    validateSettings(settings);
    final owner = graph.ownerId;
    final prefs = await SharedPreferences.getInstance();
    final cachedOwner = await RecoveryLedger.cacheOwner();
    if (cachedOwner != null && cachedOwner != owner) {
      throw StateError('The account changed before replacement.');
    }
    final id = operationId ?? const Uuid().v4();
    final path = snapshotPath(owner);
    if (await TrainingRecoverySnapshots.exists(path)) {
      final saved = Map<String, dynamic>.from(
        jsonDecode(await TrainingRecoverySnapshots.read(path)) as Map,
      );
      if (saved['operationId'] == id) {
        if (saved['ownerId'] != owner) {
          throw StateError('The replacement belongs to another account.');
        }
        await _apply(saved);
        return;
      }
    }
    await recover(ownerId: owner);
    final original = HiveService.readTrainingGraph(ownerId: owner);
    original.validate(
      allowLegacyLinks: true,
      allowLiveChildrenOfDeletedParents: true,
      allowUnowned: true,
    );
    var imported = WorkoutProgressionService.reconcileGraph(graph);
    // Tombstone identities are never revived on the server. Copying a backup
    // over a deleted graph creates a new graph, retaining all visible values.
    bool resurrects(Iterable<dynamic> old, Iterable<dynamic> next) {
      final deleted = {
        for (final dynamic row in old)
          if (row.deletedAt != null) row.id,
      };
      return next.any(
        (dynamic row) => row.deletedAt == null && deleted.contains(row.id),
      );
    }

    final survivingBlocks = {
      for (final b in imported.blocks)
        if (b.deletedAt == null) b.id,
    };
    final restoredWeeks = {
      for (final w in imported.weeks)
        if (w.deletedAt == null) w.id,
    };
    final originalBlocks = {for (final b in original.blocks) b.id: b};
    final shortensBlock = imported.blocks.any(
      (b) =>
          b.deletedAt == null &&
          b.plannedWeekCount != null &&
          (originalBlocks[b.id]?.plannedWeekCount ?? 0) > b.plannedWeekCount!,
    );
    final removesLazySlot = original.weeks.any(
      (w) =>
          w.deletedAt == null &&
          survivingBlocks.contains(w.blockId) &&
          w.id == lazyTrainingWeekId(w.splitId, w.blockId, w.number) &&
          !restoredWeeks.contains(w.id),
    );
    // Restoring an earlier schedule must not strand its next canonical slot
    // behind a tombstone, or ask sync to shrink a monotonic block duration.
    // A new graph namespace keeps both the old deletion and future allocation.
    if (resurrects(original.splits, graph.splits) ||
        resurrects(original.plans, graph.plans) ||
        resurrects(original.sessions, graph.sessions) ||
        resurrects(original.blocks, graph.blocks) ||
        resurrects(original.weeks, graph.weeks) ||
        resurrects(original.progress, graph.progress) ||
        shortensBlock ||
        removesLazySlot) {
      imported = imported.remap(ownerId: owner, remapExerciseIds: false);
    }
    final now = _stampAfter(original);
    if (stampRecords) {
      imported = imported.copyWith(
        exerciseDefinitions: [
          for (final d in imported.exerciseDefinitions)
            d.copyWith(updatedAt: now, dirty: true),
        ],
        splits: [
          for (final r in imported.splits)
            r.copyWith(updatedAt: now, dirty: true),
        ],
        plans: [
          for (final r in imported.plans)
            r.copyWith(updatedAt: now, dirty: true),
        ],
        sessions: [
          for (final r in imported.sessions)
            r.copyWith(updatedAt: now, dirty: true),
        ],
        blocks: [
          for (final r in imported.blocks)
            r.copyWith(
              plannedWeekCountUpdatedAt: SyncService.instance.durationClockFor(
                owner,
                now,
              ),
              updatedAt: now,
              dirty: true,
            ),
        ],
        weeks: [
          for (final r in imported.weeks)
            r.copyWith(updatedAt: now, dirty: true),
        ],
        progress: [
          for (final r in imported.progress)
            r.copyWith(updatedAt: now, dirty: true),
        ],
      );
    }
    List<T> merge<T>(
      List<T> old,
      List<T> next,
      String Function(T) key,
      T Function(T) tombstone,
    ) {
      final result = {for (final row in next) key(row): row};
      for (final row in old) {
        result.putIfAbsent(key(row), () => tombstone(row));
      }
      return result.values.toList();
    }

    final desired = imported.copyWith(
      exerciseDefinitions:
          {
            for (final d in original.exerciseDefinitions) d.id: d,
            for (final d in imported.exerciseDefinitions) d.id: d,
            // Restoring an old backup must not undo a durable exercise merge.
            for (final d in original.exerciseDefinitions)
              if (d.mergedIntoId != null &&
                  imported.exerciseDefinitions.any(
                    (incoming) =>
                        incoming.id == d.id && incoming.mergedIntoId == null,
                  ))
                d.id: d,
          }.values.toList(),
      splits: merge(
        original.splits,
        imported.splits,
        (r) => r.id,
        (r) =>
            r.deletedAt != null
                ? r
                : r.copyWith(deletedAt: now, updatedAt: now, dirty: true),
      ),
      plans: merge(
        original.plans,
        imported.plans,
        (r) => r.id!,
        (r) =>
            r.deletedAt != null
                ? r
                : r.copyWith(deletedAt: now, updatedAt: now, dirty: true),
      ),
      sessions: merge(
        original.sessions,
        imported.sessions,
        (r) => r.id!,
        (r) =>
            r.deletedAt != null
                ? r
                : r.copyWith(deletedAt: now, updatedAt: now, dirty: true),
      ),
      blocks: merge(
        original.blocks,
        imported.blocks,
        (r) => r.id,
        (r) =>
            r.deletedAt != null
                ? r
                : r.copyWith(deletedAt: now, updatedAt: now, dirty: true),
      ),
      weeks: merge(
        original.weeks,
        imported.weeks,
        (r) => r.id,
        (r) =>
            r.deletedAt != null
                ? r
                : r.copyWith(deletedAt: now, updatedAt: now, dirty: true),
      ),
      progress: merge(
        original.progress,
        imported.progress,
        (r) => r.id,
        (r) =>
            r.deletedAt != null
                ? r
                : r.copyWith(deletedAt: now, updatedAt: now, dirty: true),
      ),
    );
    desired.validate();
    final payload = <String, dynamic>{
      'ownerId': owner,
      'operationId': id,
      'path': path,
      'original': original.toJson(),
      'desired': desired.toJson(),
      'settings': settings,
      'preferenceUpdatedAt': now.toIso8601String(),
      'originalPreferences':
          HiveService.getAllSplitPreferencesRaw()
              .map(
                (p) => {
                  'userId': p.userId,
                  'activeSplitId': p.activeSplitId,
                  'updatedAt': p.updatedAt?.toIso8601String(),
                  'dirty': p.dirty,
                },
              )
              .toList(),
      'desiredOperations': <String, dynamic>{},
      'originalOperations': Hive.box<dynamic>(
        HiveService.trainingOperationsBox,
      ).toMap().map((key, value) => MapEntry(key.toString(), value)),
      'originalSettings': {
        for (final key in ['theme_mode', 'accent_color', 'weight_unit'])
          key: prefs.get(key),
      },
    };
    await TrainingRecoverySnapshots.write(path, jsonEncode(payload));
    await checkpoint(payload, 'snapshot');
    await _apply(payload);
  }

  /// The stamp for a replacement: [SyncClock.now], but always after every
  /// version of a row this device holds. A restore or a clear has to win over
  /// each of those (the caller synced first, so they include the server's)
  /// even when this device's clock is behind; otherwise the server would keep
  /// the newer-stamped copy and the replaced row would come back.
  ///
  /// A server that judges edit times counts no stamp as later than when it
  /// arrives, so there the bump stops at [SyncClock.now] plus the clock's
  /// tolerance: one stamp from a wrong clock (2030, say) must not stamp every
  /// restored row 2030, which an older app would then rank above every later
  /// edit made elsewhere.
  @visibleForTesting
  static DateTime stampAfter(TrainingBlockGraph original) =>
      _stampAfter(original);

  static DateTime _stampAfter(TrainingBlockGraph original) {
    final now = SyncClock.now();
    final limit =
        SyncService.instance.serverJudgesEditTimes
            ? now.add(SyncClock.tolerance)
            : null;
    var stamp = now;
    for (final DateTime? value in [
      for (final r in original.exerciseDefinitions) r.updatedAt,
      for (final r in original.splits) r.updatedAt,
      for (final r in original.blocks) r.updatedAt,
      for (final r in original.weeks) r.updatedAt,
      for (final r in original.plans) r.updatedAt,
      for (final r in original.sessions) r.updatedAt,
      for (final r in original.progress) r.updatedAt,
    ]) {
      if (value != null && !value.isBefore(stamp)) {
        stamp = value.add(const Duration(milliseconds: 1));
      }
    }
    return limit != null && stamp.isAfter(limit) ? limit : stamp;
  }

  Future<void> recover({required String? ownerId}) async {
    final journal = await RecoveryLedger.journal(OwnerJournal.restore, ownerId);
    if (journal == null) return;
    if (journal['ownerId'] != ownerId ||
        journal['path'] != snapshotPath(ownerId)) {
      throw StateError('Conflicting replacement recovery scope.');
    }
    final payload = Map<String, dynamic>.from(
      jsonDecode(await TrainingRecoverySnapshots.read(snapshotPath(ownerId)))
          as Map,
    );
    if (payload['ownerId'] != ownerId ||
        payload['operationId'] != journal['operationId']) {
      throw StateError('Conflicting replacement safety copy.');
    }
    await _apply(payload);
    _ready(ownerId);
  }

  Future<void> _apply(Map<String, dynamic> payload) async {
    final owner = payload['ownerId'] as String?;
    final graph = TrainingBlockGraph.fromJson(
      Map<String, dynamic>.from(payload['desired'] as Map),
    );
    graph.validate();
    if (graph.ownerId != owner) {
      throw StateError('Conflicting replacement owner.');
    }
    // This fixed replacement supersedes prior creation/relabel intents. The
    // original operations remain in the safety payload for explicit rollback.
    final operations = Hive.box<dynamic>(HiveService.trainingOperationsBox);
    await operations.clear();
    await operations.putAll(
      Map<String, dynamic>.from(
        payload['desiredOperations'] as Map? ?? const {},
      ),
    );
    await operations.flush();

    for (final d in graph.exerciseDefinitions) {
      await ExerciseCatalog.put(d);
    }
    for (final split in graph.splits) {
      await HiveService.putSplitRaw(split);
    }
    for (final block in graph.blocks) {
      await HiveService.putTrainingBlockRaw(block);
    }
    for (final week in graph.weeks) {
      await HiveService.putTrainingWeekRaw(week);
    }
    await HiveService.flushAllWorkoutData();
    await checkpoint(payload, 'parents');
    for (final plan in graph.plans) {
      await HiveService.putPlanRaw(plan);
    }
    await HiveService.flushAllWorkoutData();
    await checkpoint(payload, 'plans');
    for (final session in graph.sessions) {
      await HiveService.putSessionRaw(session);
    }
    await HiveService.flushAllWorkoutData();
    await checkpoint(payload, 'sessions');
    for (final progress in graph.progress) {
      await HiveService.putWorkoutProgressRaw(progress);
    }
    await HiveService.flushAllWorkoutData();
    await checkpoint(payload, 'progress');
    if (graph.activeSplitId case final active?) {
      await HiveService.setActiveSplitForRecovery(
        HiveService.preferenceKey(owner),
        active,
        DateTime.parse(payload['preferenceUpdatedAt'] as String),
      );
    }
    final settings = Map<String, dynamic>.from(payload['settings'] as Map);
    validateSettings(settings);
    final prefs = await SharedPreferences.getInstance();
    Future<void> written(Future<bool> write) async {
      if (!await write) throw StateError('Could not save restored settings.');
    }

    if (settings.containsKey('themeMode')) {
      await written(prefs.setInt('theme_mode', settings['themeMode'] as int));
    }
    if (settings.containsKey('accentIndex')) {
      await written(
        prefs.setInt('accent_color', settings['accentIndex'] as int),
      );
    }
    if (settings.containsKey('weightUnit')) {
      await written(
        prefs.setString('weight_unit', settings['weightUnit'] as String),
      );
    }
    if (settings.containsKey('weekStartsOn')) {
      await written(
        prefs.setInt('week_starts_on', settings['weekStartsOn'] as int),
      );
    }
    if (settings.containsKey('planColorsInWorkouts')) {
      await written(
        prefs.setBool(
          'plan_colors_in_workouts',
          settings['planColorsInWorkouts'] as bool,
        ),
      );
    }
    await checkpoint(payload, 'settings');
    await HiveService.flushAllWorkoutData();
    HiveService.readTrainingGraph(ownerId: owner).validate();
    await checkpoint(payload, 'complete');
    await RecoveryLedger.clearJournals(owner, [OwnerJournal.restore]);
  }

  Future<void> checkpoint(Map<String, dynamic> journal, String phase) async {
    await RecoveryLedger.writeJournal(
      OwnerJournal.restore,
      journal['ownerId'] as String?,
      {
        'ownerId': journal['ownerId'],
        'operationId': journal['operationId'],
        'path': journal['path'],
        'phase': phase,
      },
    );
    await onPhase?.call(phase);
  }

  static void validateSettings(Map<String, dynamic> values) {
    if (values.containsKey('themeMode') &&
        (values['themeMode'] is! int ||
            (values['themeMode'] as int) < 0 ||
            (values['themeMode'] as int) > 2)) {
      throw const FormatException('Invalid backup theme.');
    }
    if (values.containsKey('accentIndex') &&
        (values['accentIndex'] is! int ||
            (values['accentIndex'] as int) < 0 ||
            (values['accentIndex'] as int) > 7)) {
      throw const FormatException('Invalid backup accent.');
    }
    if (values.containsKey('weightUnit') &&
        // The app stores and exports `lbs`; `lb` is kept for older files.
        !['kg', 'lbs', 'lb'].contains(values['weightUnit'])) {
      throw const FormatException('Invalid backup weight unit.');
    }
    if (values.containsKey('weekStartsOn') &&
        (values['weekStartsOn'] is! int ||
            (values['weekStartsOn'] as int) < DateTime.monday ||
            (values['weekStartsOn'] as int) > DateTime.sunday)) {
      throw const FormatException('Invalid backup week start.');
    }
    if (values.containsKey('planColorsInWorkouts') &&
        values['planColorsInWorkouts'] is! bool) {
      throw const FormatException('Invalid backup plan colors.');
    }
  }
}
