import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive_ce.dart';

import '../models/split.dart';
import '../models/training_block.dart';
import '../models/training_week.dart';
import '../models/workout_plan.dart';
import '../models/workout_progress.dart';
import '../models/workout_session.dart';
import '../utils/training_block_identity.dart';
import 'exercise_catalog.dart';
import 'exercise_identity_migration.dart';
import 'hive_service.dart';
import 'recovery_ledger.dart';
import 'sync_service.dart';
import 'training_block_graph.dart';
import 'training_recovery_snapshots.dart';
import 'workout_progression_service.dart';

/// What the rescue of work out of remotely deleted blocks did in one
/// preparation. [rescued] and [skipped] hold deleted block ids; a skipped block
/// is left to the older cascade, which tombstones the live work in it, so every
/// skip is also logged with its reason (ids and reasons only, no user data).
@visibleForTesting
class BlockRescueReport {
  final List<String> rescued = [];
  final Map<String, String> skipped = {};

  /// How often the graph with every rescue applied failed validation, so the
  /// blocks were then rescued one at a time.
  int fallbacks = 0;
}

class TrainingPreparationException implements Exception {
  final Object cause;
  final String? safetySnapshotPath;
  const TrainingPreparationException(this.cause, {this.safetySnapshotPath});

  @override
  String toString() =>
      'Your training data could not be prepared. Retry or export the safety copy. ($cause)';
}

/// The same normalization is used on startup, late legacy delivery, and import.
/// It only inserts missing structure/progress and fills missing session links.
/// It never treats a historical completion as a new progression event.
class TrainingBlockMigration {
  String _ownerKey(String? ownerId) =>
      ownerId == null ? 'offline' : Uri.encodeComponent(ownerId);

  String snapshotPath(String? ownerId) =>
      TrainingRecoverySnapshots.path('safety', _ownerKey(ownerId));

  Future<void> normalize({required String? ownerId}) => SyncService.instance
      .runExclusiveLocalMutation(() => normalizeUnderGate(ownerId: ownerId));

  /// Used by callers which already own the exclusive local mutation gate.
  Future<void> normalizeUnderGate({required String? ownerId}) async {
    String? path;
    try {
      await HiveService.openTrainingBoxes();
      _validateOwner(ownerId);
      path = snapshotPath(ownerId);
      final journal =
          await RecoveryLedger.journal(OwnerJournal.normalization, ownerId) ??
          <String, dynamic>{'path': path};
      // A completed normalization may be followed by late legacy inputs.
      // Snapshot those before touching them; pending recovery keeps its original.
      final needsExercises =
          HiveService.getAllPlansRaw().any(
            (p) => p.exercises.any((e) => e.exerciseId == null),
          ) ||
          HiveService.getAllSessionsRaw().any(
            (s) => s.exercises.any((e) => e.exerciseId == null),
          );
      final needsLinks = HiveService.getAllSessionsRaw().any(
        (s) => s.trainingWeekId == null,
      );
      final needsMetadata =
          HiveService.getAllTrainingBlocksRaw().any(
            (b) => b.plannedWeekCount == null,
          ) ||
          HiveService.getAllWorkoutProgressRaw().any(
            (p) => p.availableWeekIds == null,
          );
      final complete = journal['phase'] == 'complete';
      final needsSnapshot =
          !await TrainingRecoverySnapshots.exists(path) ||
          (complete && (needsLinks || needsMetadata || needsExercises));
      // This runs at every launch and twice in every sync, and almost always
      // finds the data as it left it. Then it only reads: no journal phase and
      // no flush to disk.
      final settled =
          complete &&
          !needsSnapshot &&
          Hive.box<dynamic>(HiveService.trainingOperationsBox).isEmpty;
      if (needsSnapshot) {
        await TrainingRecoverySnapshots.write(
          path,
          jsonEncode({
            'ownerId': ownerId,
            'exerciseDefinitions':
                ExerciseCatalog.stored.map((d) => d.toJson()).toList(),
            'splits':
                HiveService.getAllSplitsRaw()
                    .map(
                      (s) => {
                        ...s.toJson(),
                        'userId': s.userId,
                        'dirty': s.dirty,
                      },
                    )
                    .toList(),
            'plans':
                HiveService.getAllPlansRaw()
                    .map(
                      (p) => {
                        ...p.toJson(),
                        'userId': p.userId,
                        'dirty': p.dirty,
                      },
                    )
                    .toList(),
            'sessions':
                HiveService.getAllSessionsRaw()
                    .map(
                      (s) => {
                        ...s.toJson(),
                        'userId': s.userId,
                        'dirty': s.dirty,
                      },
                    )
                    .toList(),
            'blocks':
                HiveService.getAllTrainingBlocksRaw()
                    .map((b) => {...b.toJson(), 'dirty': b.dirty})
                    .toList(),
            'weeks':
                HiveService.getAllTrainingWeeksRaw()
                    .map((w) => {...w.toJson(), 'dirty': w.dirty})
                    .toList(),
            'progress':
                HiveService.getAllWorkoutProgressRaw()
                    .map((p) => {...p.toJson(), 'dirty': p.dirty})
                    .toList(),
            'operations': Hive.box<dynamic>(
              HiveService.trainingOperationsBox,
            ).toMap().map((key, value) => MapEntry(key.toString(), value)),
          }),
        );
      }
      if (!settled) await checkpoint(ownerId, journal, 'snapshot');
      await HiveService.recoverTrainingOperations(ownerId: ownerId);
      final count = HiveService.getAllSessionsRaw().length;
      final TrainingBlockGraph stored;
      final TrainingBlockGraph prepared;
      try {
        stored = _readGraph(ownerId);
        prepared = prepareGraph(stored, rescue: rescueAvailableFor(ownerId));
      } catch (_) {
        // The data has gone bad since it was settled. Marked unfinished, so
        // the next pass keeps the safety copy from when it was good.
        if (settled) await checkpoint(ownerId, journal, 'snapshot');
        rethrow;
      }
      // Worked out before anything is awaited, so a row this pass leaves alone
      // and the user saves while the rows below are written is never put back
      // to what was read here.
      final definitions = _changed(
        stored.exerciseDefinitions,
        prepared.exerciseDefinitions,
        (d) => d.id,
        (d) => d.toJson(),
      );
      final blocks = _changed(
        stored.blocks,
        prepared.blocks,
        (b) => b.id,
        (b) => b.toJson(),
      );
      final weeks = _changed(
        stored.weeks,
        prepared.weeks,
        (w) => w.id,
        (w) => w.toJson(),
      );
      final plans = _changed(
        stored.plans,
        prepared.plans,
        (p) => p.id,
        (p) => p.toJson(),
      );
      final sessions = _changed(
        stored.sessions,
        prepared.sessions,
        (s) => s.id,
        (s) => s.toJson(),
      );
      final progress = _changed(
        stored.progress,
        prepared.progress,
        (p) => p.id,
        (p) => p.toJson(),
      );
      if (settled) {
        if (definitions.isEmpty &&
            blocks.isEmpty &&
            weeks.isEmpty &&
            plans.isEmpty &&
            sessions.isEmpty &&
            progress.isEmpty) {
          return;
        }
        await checkpoint(ownerId, journal, 'snapshot');
      }
      for (final d in definitions) {
        await ExerciseCatalog.put(d);
      }
      await Hive.box<dynamic>(ExerciseCatalog.boxName).flush();
      for (final block in blocks) {
        await HiveService.putTrainingBlockRaw(block);
      }
      for (final week in weeks) {
        final old = HiveService.getTrainingWeekById(week.id);
        if (old != null && old.number != week.number) {
          await HiveService.persistTrainingWeekRebase(week, ownerId: ownerId);
        } else {
          await HiveService.putTrainingWeekRaw(week);
        }
      }
      await HiveService.flushTrainingData();
      await checkpoint(ownerId, journal, 'parents');
      for (final plan in plans) {
        await HiveService.putPlanRaw(plan);
      }
      for (final session in sessions) {
        // Relabelling a week above has already relabelled its sessions.
        if (_differs(
          HiveService.getSessionById(session.id!),
          session,
          (s) => s.toJson(),
        )) {
          await HiveService.putSessionRaw(session);
        }
      }
      await HiveService.flushTrainingData();
      await checkpoint(ownerId, journal, 'links');
      for (final value in progress) {
        await HiveService.putWorkoutProgressRaw(value);
      }
      await HiveService.flushTrainingData();
      await checkpoint(ownerId, journal, 'progress');
      _readGraph(ownerId).validate();
      if (HiveService.getAllSessionsRaw().length != count) {
        throw StateError('Training verification failed.');
      }
      await HiveService.flushTrainingData();
      await checkpoint(ownerId, journal, 'verification');
      await HiveService.recoverTrainingOperation(ownerId: ownerId);
      await checkpoint(ownerId, journal, 'complete');
    } catch (error) {
      throw TrainingPreparationException(error, safetySnapshotPath: path);
    }
  }

  /// The rows of [after] that are new or differ from [before]. A row the pass
  /// left alone is the same object and is not encoded, which is nearly every
  /// row nearly every time.
  static List<T> _changed<T>(
    List<T> before,
    List<T> after,
    String? Function(T row) id,
    Map<String, dynamic> Function(T row) json,
  ) {
    final stored = {for (final row in before) id(row): row};
    return [
      for (final row in after)
        if (_differs(stored[id(row)], row, json)) row,
    ];
  }

  static bool _differs<T>(
    T? old,
    T row,
    Map<String, dynamic> Function(T row) json,
  ) =>
      !identical(old, row) &&
      (old == null || jsonEncode(json(old)) != jsonEncode(json(row)));

  /// Flush phase metadata separately from the safety copy, to [ownerId]'s
  /// journal in the [RecoveryLedger] (null for the unowned cache).
  /// Overridable by storage integrations which need a different journal
  /// backend.
  Future<void> checkpoint(
    String? ownerId,
    Map<String, dynamic> journal,
    String phase,
  ) async {
    journal['phase'] = phase;
    await RecoveryLedger.writeJournal(
      OwnerJournal.normalization,
      ownerId,
      journal,
    );
  }

  /// Whether work in [owner]'s data may be rescued out of a deleted block:
  /// only where the uploads of a rescue are accepted, which is local-only data
  /// or an account whose negotiated training schema is 4 or higher. A server
  /// below 4 restores a stored session's evidence over the rescued one and
  /// refuses the relinked row on every sync. An account whose level is not
  /// known yet counts as below 4. Callers pass this as `rescue` for the graph
  /// of the same owner.
  static bool rescueAvailableFor(String? owner) =>
      SyncService.instance.blockLifecycleAvailable(owner);

  /// Normalizes [input] into a valid graph. With [rescue], rescuing live work
  /// out of a block another replica deleted is applied first; it can never be
  /// the reason this throws. Without it the result is exactly what the app did
  /// before rescue existed: the live work in a deleted block is tombstoned
  /// with it. [rescue] is a parameter, not read here, so this stays pure. If the graph with every rescue fails validation the blocks are
  /// rescued one at a time and a block is kept only if the graph still
  /// validates with it; one which does not is left to the older cascade and
  /// logged, and the other blocks stay rescued.
  static TrainingBlockGraph prepareGraph(
    TrainingBlockGraph input, {
    required bool rescue,
  }) => prepareGraphReporting(input, rescue: rescue).graph;

  /// [prepareGraph] with a report of what the rescue did.
  @visibleForTesting
  static ({TrainingBlockGraph graph, BlockRescueReport report})
  prepareGraphReporting(TrainingBlockGraph input, {bool rescue = true}) {
    if (!rescue) {
      return (graph: _prepareGraph(input), report: BlockRescueReport());
    }
    final all = BlockRescueReport();
    try {
      final graph = _prepareGraph(input, report: all);
      _logRescueSkips(all);
      return (graph: graph, report: all);
    } catch (_) {
      // Nothing was rescued, so rescue is not the reason.
      if (all.rescued.isEmpty) rethrow;
    }
    // If the pre-rescue path throws as well, rescue is not the reason: that
    // error is the result.
    var best = _prepareGraph(input);
    final report =
        BlockRescueReport()
          ..fallbacks = 1
          ..skipped.addAll(all.skipped);
    debugPrint(
      'Training block rescue: the rescued graph is invalid, trying '
      '${all.rescued.length} block(s) one at a time.',
    );
    final accepted = <String>{};
    for (final id in all.rescued) {
      try {
        best = _prepareGraph(
          input,
          report: BlockRescueReport(),
          allowed: {...accepted, id},
        );
        accepted.add(id);
        report.rescued.add(id);
      } catch (error) {
        report.skipped[id] = 'the graph does not validate with it ($error)';
      }
    }
    _logRescueSkips(report);
    return (graph: best, report: report);
  }

  static void _logRescueSkips(BlockRescueReport report) {
    for (final entry in report.skipped.entries) {
      debugPrint(
        'Training block rescue skipped for block ${entry.key}: ${entry.value}. '
        'Its live workouts follow the older cascade.',
      );
    }
  }

  /// An extra check run on every prepared graph, for tests of the isolation of
  /// a block whose rescue makes the graph invalid.
  @visibleForTesting
  static void Function(TrainingBlockGraph graph)? extraValidationForTesting;

  /// The pre-rescue behaviour, for tests that compare against it.
  @visibleForTesting
  static TrainingBlockGraph prepareGraphWithoutRescue(
    TrainingBlockGraph input,
  ) => _prepareGraph(input);

  /// Without a [report] no rescue runs. [allowed] limits the rescue to those
  /// deleted block ids.
  static TrainingBlockGraph _prepareGraph(
    TrainingBlockGraph input, {
    BlockRescueReport? report,
    Set<String>? allowed,
  }) {
    input = ExerciseIdentityMigration.prepare(input);
    input.validate(
      allowLegacyLinks: true,
      allowLiveChildrenOfDeletedParents: true,
    );
    final splits = {for (final s in input.splits) s.id: s};
    // The rows themselves, not copies. A change below always puts a copy in
    // the map, so a row this pass leaves alone comes out as the same object,
    // which is how [normalizeUnderGate] knows there is nothing to write.
    final plans = {for (final p in input.plans) p.id!: p};
    final blocks = {for (final b in input.blocks) b.id: b};
    final weeks = {for (final w in input.weeks) w.id: w};
    final sessions = {for (final s in input.sessions) s.id!: s};
    final progress = {for (final p in input.progress) p.id: p};
    DateTime stamp(DateTime? child, DateTime? parent, DateTime deletion) =>
        child != null && child.isAfter(parent ?? deletion)
            ? child
            : parent ?? deletion;
    // A parent tombstone is a durable outcome, including after interruption.
    for (final p in plans.values.toList()) {
      final parent = splits[p.splitId]!;
      if (parent.deletedAt != null && p.deletedAt == null) {
        plans[p.id!] = p.copyWith(
          deletedAt: parent.deletedAt,
          updatedAt: stamp(p.updatedAt, parent.updatedAt, parent.deletedAt!),
          dirty: true,
        );
      }
    }
    for (final b in blocks.values.toList()) {
      final parent = splits[b.splitId]!;
      if (parent.deletedAt != null && b.deletedAt == null) {
        blocks[b.id] = b.copyWith(
          deletedAt: parent.deletedAt,
          updatedAt: stamp(b.updatedAt, parent.updatedAt, parent.deletedAt!),
          dirty: true,
        );
      }
    }
    if (report != null) {
      _rescueDeletedBlocks(
        report: report,
        allowed: allowed,
        ownerId: input.ownerId,
        splits: splits,
        plans: plans,
        blocks: blocks,
        weeks: weeks,
        sessions: sessions,
        progress: progress,
      );
    }
    for (final w in weeks.values.toList()) {
      final parent = blocks[w.blockId]!;
      if (parent.deletedAt != null && w.deletedAt == null) {
        weeks[w.id] = w.copyWith(
          deletedAt: parent.deletedAt,
          updatedAt: stamp(w.updatedAt, parent.updatedAt, parent.deletedAt!),
          dirty: true,
        );
      }
    }
    for (final s in sessions.values.toList()) {
      final parent = splits[s.splitId]!;
      final week = weeks[s.trainingWeekId];
      final deleted = parent.deletedAt ?? week?.deletedAt;
      if (deleted != null && s.deletedAt == null) {
        sessions[s.id!] = s.copyWith(
          deletedAt: deleted,
          updatedAt: stamp(s.updatedAt, parent.updatedAt, deleted),
          dirty: true,
        );
      }
    }
    for (final p in progress.values.toList()) {
      final parent = plans[p.planId]!;
      final week = weeks[p.activeWeekId]!;
      final deleted = parent.deletedAt ?? week.deletedAt;
      if (deleted != null && p.deletedAt == null) {
        progress[p.id] = p.copyWith(
          deletedAt: deleted,
          updatedAt: stamp(p.updatedAt, parent.updatedAt, deleted),
          dirty: true,
        );
      }
    }
    for (final split in splits.values) {
      final legacy =
          sessions.values
              .where((s) => s.splitId == split.id && s.trainingWeekId == null)
              .toList();
      final existing =
          blocks.values.where((b) => b.splitId == split.id).toList();
      if (legacy.isEmpty && existing.isNotEmpty) continue;
      final id = legacyTrainingBlockId(split.id);
      if (blocks[id]?.deletedAt != null && split.deletedAt == null) {
        throw const FormatException(
          'A deleted legacy block cannot be restored.',
        );
      }
      blocks.putIfAbsent(
        id,
        () => TrainingBlock(
          id: id,
          splitId: split.id,
          name: 'Block 1',
          position: 0,
          createdAt: split.createdAt,
          deletedAt: split.deletedAt,
          userId: input.ownerId,
          dirty: true,
        ),
      );
      final numbers = legacy.map((s) => s.weekNumber).toSet();
      if (numbers.isEmpty && !weeks.values.any((w) => w.blockId == id)) {
        numbers.add(1);
      }
      for (final number in numbers.toList()..sort()) {
        final weekId = legacyTrainingWeekId(split.id, number);
        if (weeks[weekId]?.deletedAt != null && split.deletedAt == null) {
          throw const FormatException(
            'A deleted legacy week cannot be restored.',
          );
        }
        final conflicts =
            weeks.values
                .where(
                  (w) =>
                      w.blockId == id &&
                      w.number == number &&
                      w.id != weekId &&
                      w.deletedAt == null,
                )
                .toList()
              ..sort((a, b) => a.id.compareTo(b.id));
        for (final conflict in conflicts) {
          var highest = number;
          for (final w in weeks.values.where(
            (w) => w.blockId == id && w.deletedAt == null,
          )) {
            if (w.number > highest) highest = w.number;
          }
          for (final n in numbers) {
            if (n > highest) highest = n;
          }
          final rebased = conflict.copyWith(number: highest + 1, dirty: true);
          weeks[rebased.id] = rebased;
          for (final s
              in sessions.values
                  .where((s) => s.trainingWeekId == rebased.id)
                  .toList()) {
            sessions[s.id!] = s.copyWith(
              weekNumber: rebased.number,
              dirty: true,
            );
          }
        }
        weeks.putIfAbsent(
          weekId,
          () => TrainingWeek(
            id: weekId,
            splitId: split.id,
            blockId: id,
            number: number,
            createdAt: split.createdAt,
            deletedAt: split.deletedAt,
            userId: input.ownerId,
            dirty: true,
          ),
        );
      }
    }
    // A pull can deliver the server's accepted append while another replica's
    // unsent append still carries the same number. Settle these before strict
    // graph validation, using the journaled writer below for persisted relabels.
    for (final block in blocks.values.where((b) => b.deletedAt == null)) {
      final live =
          weeks.values
              .where((w) => w.blockId == block.id && w.deletedAt == null)
              .toList();
      var highest = live.fold<int>(
        0,
        (max, w) => w.number > max ? w.number : max,
      );
      final byNumber = <int, List<TrainingWeek>>{};
      for (final week in live) {
        byNumber.putIfAbsent(week.number, () => []).add(week);
      }
      for (final number in byNumber.keys.toList()..sort()) {
        final collisions = byNumber[number]!;
        if (collisions.length < 2) continue;
        collisions.sort((a, b) {
          bool legacy(TrainingWeek w) =>
              w.id == legacyTrainingWeekId(w.splitId, w.number);
          if (legacy(a) != legacy(b)) return legacy(a) ? -1 : 1;
          if ((a.dirty == true) != (b.dirty == true)) {
            return a.dirty == true ? 1 : -1;
          }
          return a.id.compareTo(b.id);
        });
        for (final week in collisions.skip(1)) {
          final rebased = week.copyWith(number: ++highest, dirty: true);
          weeks[week.id] = rebased;
          for (final row
              in sessions.values
                  .where((s) => s.trainingWeekId == week.id)
                  .toList()) {
            sessions[row.id!] = row.copyWith(
              weekNumber: rebased.number,
              dirty: true,
            );
          }
        }
      }
    }
    for (final s in sessions.values.toList()) {
      if (s.trainingWeekId != null) continue;
      var planId = s.planId;
      if (planId == null) {
        final matches =
            plans.values
                .where((p) => p.splitId == s.splitId && p.name == s.planName)
                .toList();
        if (matches.length == 1) planId = matches.single.id;
      }
      sessions[s.id!] = s.copyWith(
        planId: planId,
        trainingWeekId: legacyTrainingWeekId(s.splitId!, s.weekNumber),
      );
    }
    int blockOrder(TrainingBlock a, TrainingBlock b) {
      final order = a.position.compareTo(b.position);
      return order == 0 ? a.id.compareTo(b.id) : order;
    }

    int weekOrder(TrainingWeek a, TrainingWeek b) {
      final order = a.number.compareTo(b.number);
      return order == 0 ? a.id.compareTo(b.id) : order;
    }

    for (final plan in plans.values.where((p) => p.deletedAt == null)) {
      if (progress.values.any((p) => p.planId == plan.id)) continue;
      final split = splits[plan.splitId]!;
      if (split.deletedAt != null) continue;
      final suppliedBlocks =
          blocks.values
              .where((b) => b.splitId == plan.splitId && b.deletedAt == null)
              .toList()
            ..sort(blockOrder);
      if (suppliedBlocks.isEmpty) {
        throw const FormatException('No live training block.');
      }
      final available =
          weeks.values
              .where(
                (w) =>
                    w.blockId == suppliedBlocks.first.id && w.deletedAt == null,
              )
              .toList()
            ..sort(weekOrder);
      if (available.isEmpty) {
        throw const FormatException('No supplied training week.');
      }
      final availableIds = available.map((w) => w.id).toSet();
      final logs =
          sessions.values
              .where(
                (s) =>
                    s.planId == plan.id &&
                    s.splitId == plan.splitId &&
                    s.deletedAt == null &&
                    availableIds.contains(s.trainingWeekId),
              )
              .toList();
      final drafts =
          logs.where((s) => !s.isCompleted).toList()..sort((a, b) {
            if (a.isTimerRunning != b.isTimerRunning) {
              return a.isTimerRunning ? -1 : 1;
            }
            return compareSessionRecency(b, a);
          });
      var active = available.first.id;
      var state = WorkoutProgressState.ready;
      if (drafts.isNotEmpty) {
        active = drafts.first.trainingWeekId!;
      } else {
        final done = logs.where((s) => s.isCompleted).toList();
        if (done.isNotEmpty) {
          final highest = done
              .map((s) => s.weekNumber)
              .reduce((a, b) => a > b ? a : b);
          final next = available.where((w) => w.number > highest).toList();
          active = next.isEmpty ? available.last.id : next.first.id;
          if (next.isEmpty) state = WorkoutProgressState.awaitingBoundary;
        }
      }
      final id = workoutProgressId(plan.splitId!, plan.id!);
      progress[id] = WorkoutProgress(
        id: id,
        splitId: plan.splitId!,
        planId: plan.id!,
        activeWeekId: active,
        state: state,
        revision: initialProgressRevision(plan.splitId!, plan.id!),
        userId: input.ownerId,
        dirty: true,
      );
    }
    // An old block's allocated labels defined its duration. New blocks keep
    // their explicit duration even when only the first slot is allocated.
    for (final block in blocks.values.toList()) {
      if (block.plannedWeekCount != null) continue;
      final count = weeks.values
          .where((w) => w.blockId == block.id && w.deletedAt == null)
          .fold<int>(
            1,
            (highest, w) => w.number > highest ? w.number : highest,
          );
      blocks[block.id] = block.copyWith(plannedWeekCount: count, dirty: true);
    }
    // A shorter count can reach a replica which already allocated a later
    // week. The count follows the allocated weeks; the clock and updatedAt stay
    // so the larger count wins the tie everywhere.
    for (final block in blocks.values.toList()) {
      final count = block.plannedWeekCount;
      if (block.deletedAt != null || count == null) continue;
      final highest = weeks.values
          .where((w) => w.blockId == block.id && w.deletedAt == null)
          .fold<int>(0, (top, w) => w.number > top ? w.number : top);
      if (count < highest) {
        blocks[block.id] = block.copyWith(
          plannedWeekCount: highest,
          dirty: true,
        );
      }
    }
    for (final p in progress.values.toList()) {
      if (p.availableWeekIds != null) continue;
      final reached = <String>{p.activeWeekId};
      for (final session in sessions.values.where(
        (s) => s.planId == p.planId && s.splitId == p.splitId,
      )) {
        if (session.trainingWeekId case final id?) reached.add(id);
        if (session.completionTransition?['nextWeekId'] case final String id) {
          reached.add(id);
        }
      }
      // For pre-lazy progress, keep earlier supplied slots in each reached
      // block. Never infer reach from another workout or empty future rows.
      if (p.availableWeekIds == null) {
        final highest = <String, int>{};
        for (final id in reached) {
          final w = weeks[id];
          if (w != null && w.number > (highest[w.blockId] ?? 0)) {
            highest[w.blockId] = w.number;
          }
        }
        reached.addAll(
          weeks.values
              .where(
                (w) =>
                    w.splitId == p.splitId &&
                    w.number <= (highest[w.blockId] ?? 0),
              )
              .map((w) => w.id),
        );
      }
      final ordered =
          reached.toList()..sort((a, b) {
            final left = weeks[a]!;
            final right = weeks[b]!;
            final order = blockOrder(
              blocks[left.blockId]!,
              blocks[right.blockId]!,
            );
            return order == 0 ? weekOrder(left, right) : order;
          });
      if (p.availableWeekIds == null ||
          jsonEncode(ordered) != jsonEncode(p.availableWeekIds)) {
        progress[p.id] = p.copyWith(availableWeekIds: ordered, dirty: true);
      }
    }
    final graph = input.copyWith(
      plans: plans.values.toList(),
      sessions: sessions.values.toList(),
      blocks: blocks.values.toList(),
      weeks: weeks.values.toList(),
      progress: progress.values.toList(),
    );
    graph.validate();
    extraValidationForTesting?.call(graph);
    return WorkoutProgressionService.reconcileGraph(graph);
  }

  /// A deleted block must never take live work with it. When a replica deleted
  /// a block that this device still uses, every live session in it (whatever
  /// its plan's state: a deleted plan keeps its sessions as history) and the
  /// live progress of live plans move into a successor block with an ID derived
  /// from the deleted one, so every replica rescuing it chooses the same rows.
  ///
  /// Only a live session in the block's weeks or a progress row whose active
  /// week is in the block triggers a rescue. A progress row that merely lists a
  /// week of the block as available does not: a user's own delete leaves such
  /// rows behind and must stay deleted. Once a rescue runs, those entries move
  /// too. Sessions a restore or Clear All Data tombstoned are not live, so
  /// nothing is rescued for them.
  ///
  /// Rescue is all-or-nothing per block: a block which cannot be rescued
  /// cleanly is left exactly as the cascade below treats it without any rescue,
  /// and the reason is recorded in [report]. With [allowed], only those blocks
  /// are rescued.
  static void _rescueDeletedBlocks({
    required BlockRescueReport report,
    required Set<String>? allowed,
    required String? ownerId,
    required Map<String, Split> splits,
    required Map<String, WorkoutPlan> plans,
    required Map<String, TrainingBlock> blocks,
    required Map<String, TrainingWeek> weeks,
    required Map<String, WorkoutSession> sessions,
    required Map<String, WorkoutProgress> progress,
  }) {
    bool livePlan(String? id) =>
        id != null && plans.containsKey(id) && plans[id]!.deletedAt == null;
    final skipped = report.skipped;
    // Each pass can only move work off a deleted block, so this settles.
    for (var pass = 0; pass < 8; pass++) {
      var rescued = false;
      final deleted =
          blocks.values
              .where(
                (b) =>
                    b.deletedAt != null &&
                    !skipped.containsKey(b.id) &&
                    splits[b.splitId]?.deletedAt == null &&
                    splits.containsKey(b.splitId),
              )
              .toList()
            ..sort((a, b) => a.id.compareTo(b.id));
      // The usual case: no deleted block, so nothing to rescue.
      if (deleted.isEmpty) return;
      // A completion whose progress write never happened is still pending: its
      // evidence expects the progress row's current revision, which a rescue
      // replaces. Settle those first, on a copy, so a rescued row carries the
      // advance and one left to the cascade is untouched.
      final settled = {
        for (final p
            in WorkoutProgressionService.reconcileGraph(
              TrainingBlockGraph(
                ownerId: ownerId,
                splits: splits.values.toList(),
                plans: plans.values.toList(),
                sessions: sessions.values.toList(),
                blocks: blocks.values.toList(),
                weeks: weeks.values.toList(),
                progress: progress.values.toList(),
              ),
            ).progress)
          p.id: p,
      };
      for (final x in deleted) {
        final xWeeks = {
          for (final w in weeks.values)
            if (w.blockId == x.id) w.id: w,
        };
        if (xWeeks.isEmpty) continue;
        final movedSessions =
            sessions.values.where((s) {
              if (s.deletedAt != null || s.splitId != x.splitId) return false;
              if (xWeeks.containsKey(s.trainingWeekId)) return true;
              final t = s.completionTransition;
              return t != null &&
                  (xWeeks.containsKey(t['sourceWeekId']) ||
                      xWeeks.containsKey(t['nextWeekId']));
            }).toList();
        final activeProgress =
            settled.values
                .where(
                  (p) =>
                      p.deletedAt == null &&
                      livePlan(p.planId) &&
                      xWeeks.containsKey(p.activeWeekId),
                )
                .toList();
        if (movedSessions.isEmpty && activeProgress.isEmpty) continue;
        if (allowed != null && !allowed.contains(x.id)) {
          skipped[x.id] = 'left out of the rescue after a validation failure';
          continue;
        }
        final movedProgress =
            settled.values
                .where(
                  (p) =>
                      p.deletedAt == null &&
                      livePlan(p.planId) &&
                      (xWeeks.containsKey(p.activeWeekId) ||
                          (p.availableWeekIds ?? const <String>[]).any(
                            xWeeks.containsKey,
                          )),
                )
                .toList();
        final numbers = <int>{};
        for (final s in movedSessions) {
          final t = s.completionTransition;
          for (final id in [
            s.trainingWeekId,
            t?['sourceWeekId'],
            t?['nextWeekId'],
          ]) {
            if (xWeeks[id] case final w?) numbers.add(w.number);
          }
        }
        for (final p in movedProgress) {
          for (final id in [p.activeWeekId, ...?p.availableWeekIds]) {
            if (xWeeks[id] case final w?) numbers.add(w.number);
          }
        }
        if (numbers.isEmpty) {
          skipped[x.id] = 'none of its weeks can be identified';
          continue;
        }
        final highest = numbers.reduce((a, b) => a > b ? a : b);
        // Find the successor: the derived block, or the next derivation when
        // that one (or one of the weeks it needs) is itself tombstoned.
        var targetId = rescuedTrainingBlockId(x.id);
        TrainingBlock? target;
        Map<int, String>? weekIds;
        for (var i = 0; i < 16; i++) {
          final existing = blocks[targetId];
          final candidate = <int, String>{};
          var usable =
              existing == null ||
              (existing.deletedAt == null && existing.splitId == x.splitId);
          for (final n in numbers) {
            if (!usable) break;
            final live =
                weeks.values
                    .where(
                      (w) =>
                          w.blockId == targetId &&
                          w.number == n &&
                          w.deletedAt == null,
                    )
                    .toList()
                  ..sort((a, b) => a.id.compareTo(b.id));
            if (live.isNotEmpty) {
              candidate[n] = live.first.id;
              continue;
            }
            final lazy = lazyTrainingWeekId(x.splitId, targetId, n);
            if (weeks[lazy] != null) {
              usable = false;
            } else {
              candidate[n] = lazy;
            }
          }
          if (usable) {
            target = existing;
            weekIds = candidate;
            break;
          }
          targetId = rescuedTrainingBlockId(targetId);
        }
        if (weekIds == null || weekIds.length != numbers.length) {
          skipped[x.id] = 'no usable successor block id';
          continue;
        }
        // Week ids map by id: each source week goes to the successor's week of
        // its number. Weeks of one block sharing a number (one of them
        // tombstoned) share that target, so anything which would then collapse
        // two distinct weeks of a completion into one makes the block
        // unrescuable rather than invalid.
        String? remap(String? id) {
          final w = xWeeks[id];
          return w == null ? id : weekIds![w.number];
        }

        final targetWeekIds = weekIds.values.toSet();
        final stagedSessions = <String, WorkoutSession>{};
        var clean = true;
        for (final s in movedSessions) {
          final t = s.completionTransition;
          final week = remap(s.trainingWeekId);
          final number =
              xWeeks[s.trainingWeekId]?.number ??
              (s.trainingWeekId == null
                  ? null
                  : weeks[s.trainingWeekId]?.number);
          if (week == null || number != s.weekNumber) {
            clean = false;
            break;
          }
          Map<String, dynamic>? evidence;
          if (t != null) {
            final source = remap(t['sourceWeekId'] as String?);
            final next = remap(t['nextWeekId'] as String?);
            if (source != week ||
                (next != null &&
                    (next == source || !targetWeekIds.contains(next)))) {
              clean = false;
              break;
            }
            evidence = {...t, 'sourceWeekId': source, 'nextWeekId': next};
          }
          stagedSessions[s.id!] = s.copyWith(
            trainingWeekId: week,
            completionTransition: evidence,
            dirty: true,
          );
        }
        if (!clean) {
          skipped[x.id] = 'a session cannot be relinked cleanly';
          continue;
        }
        final stagedProgress = <String, WorkoutProgress>{};
        for (final p in movedProgress) {
          final available = <String>[];
          for (final id in p.availableWeekIds ?? const <String>[]) {
            final mapped = remap(id)!;
            if (!available.contains(mapped)) available.add(mapped);
          }
          final active = remap(p.activeWeekId)!;
          if (p.availableWeekIds != null && !available.contains(active)) {
            clean = false;
            break;
          }
          if (xWeeks.containsKey(p.activeWeekId)) {
            // The server's last-write-wins would keep its stored row, whose
            // week is deleted, over a rescued row with an unchanged revision
            // and time. Win it instead, with values every replica derives
            // alike: a revision from the old one and the successor, and a time
            // just after the row's own. Never the deletion's time: two replicas
            // holding different versions would tie there and the older one
            // could win, and a deleting device with a fast clock would hand
            // its future to every replica that rescues.
            final base =
                p.updatedAt ??
                DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
            stagedProgress[p.id] = p.copyWith(
              activeWeekId: active,
              availableWeekIds: p.availableWeekIds == null ? null : available,
              revision: rescuedProgressRevision(p.revision, targetId),
              updatedAt: base.add(const Duration(milliseconds: 1)),
              dirty: true,
            );
          } else {
            stagedProgress[p.id] = p.copyWith(
              availableWeekIds: p.availableWeekIds == null ? null : available,
              dirty: true,
            );
          }
        }
        if (!clean) {
          skipped[x.id] = 'a progress row cannot be relinked cleanly';
          continue;
        }
        final planned = [
          x.plannedWeekCount ?? 1,
          highest,
        ].reduce((a, b) => a > b ? a : b);
        if (target == null) {
          blocks[targetId] = TrainingBlock(
            id: targetId,
            splitId: x.splitId,
            name: x.name,
            position: x.position,
            createdAt: x.createdAt,
            updatedAt: x.deletedAt,
            userId: ownerId,
            plannedWeekCount: planned,
            plannedWeekCountUpdatedAt: x.plannedWeekCountUpdatedAt,
            dirty: true,
          );
        } else if ((target.plannedWeekCount ?? 0) < highest) {
          blocks[targetId] = target.copyWith(
            plannedWeekCount: highest,
            dirty: true,
          );
        }
        for (final entry in weekIds.entries) {
          if (weeks.containsKey(entry.value)) continue;
          weeks[entry.value] = TrainingWeek(
            id: entry.value,
            splitId: x.splitId,
            blockId: targetId,
            number: entry.key,
            createdAt: x.createdAt,
            updatedAt: x.deletedAt,
            userId: ownerId,
            dirty: true,
          );
        }
        sessions.addAll(stagedSessions);
        progress.addAll(stagedProgress);
        report.rescued.add(x.id);
        rescued = true;
      }
      if (!rescued) return;
    }
  }

  static int compareSessionRecency(WorkoutSession a, WorkoutSession b) {
    final update = (a.updatedAt ?? a.date).compareTo(b.updatedAt ?? b.date);
    if (update != 0) return update;
    final date = a.date.compareTo(b.date);
    return date == 0 ? (a.id ?? '').compareTo(b.id ?? '') : date;
  }

  void _validateOwner(String? ownerId) {
    bool foreign(String? owner) => owner != ownerId;
    if (ExerciseCatalog.stored.any((d) => foreign(d.userId)) ||
        HiveService.getAllSplitsRaw().any((s) => foreign(s.userId)) ||
        HiveService.getAllPlansRaw().any((p) => foreign(p.userId)) ||
        HiveService.getAllSessionsRaw().any((s) => foreign(s.userId)) ||
        HiveService.getAllTrainingBlocksRaw().any((b) => foreign(b.userId)) ||
        HiveService.getAllTrainingWeeksRaw().any((w) => foreign(w.userId)) ||
        HiveService.getAllWorkoutProgressRaw().any((p) => foreign(p.userId))) {
      throw StateError('This cache belongs to a different account.');
    }
  }

  static TrainingBlockGraph _readGraph(String? owner) => TrainingBlockGraph(
    exerciseDefinitions: ExerciseCatalog.stored,
    ownerId: owner,
    splits: HiveService.getAllSplitsRaw(),
    plans: HiveService.getAllPlansRaw(),
    sessions: HiveService.getAllSessionsRaw(),
    blocks: HiveService.getAllTrainingBlocksRaw(),
    weeks: HiveService.getAllTrainingWeeksRaw(),
    progress: HiveService.getAllWorkoutProgressRaw(),
  );
}
