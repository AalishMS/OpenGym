import 'dart:convert';

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/exercise.dart';
import '../models/exercise_definition.dart';
import '../models/exercise_template.dart';
import '../models/set.dart';
import '../models/set_template.dart';
import '../models/split.dart';
import '../models/split_preference.dart';
import '../models/training_block.dart';
import '../models/training_week.dart';
import '../models/workout_plan.dart';
import '../models/workout_progress.dart';
import '../models/workout_session.dart';
import '../utils/format.dart';
import '../utils/session_order.dart';
import '../utils/split_identity.dart';
import 'exercise_catalog.dart';
import 'live_session_index.dart';
import 'recovery_ledger.dart';
import 'sync_service.dart';
import 'training_block_graph.dart';
import 'training_block_migration.dart';
import 'training_block_restore.dart';
import 'training_week_choices.dart';
import 'workout_progression_service.dart';

/// The key a cache with no account files its active split under. No account
/// has it, so it never reaches sync; signing in adopts it.
const String kLocalPreferenceKey = 'local';

/// A row's sync stamps as they were read, by `kind/id` (see
/// `OwnedRows.readAs`): what tells a row edited since, in place or not.
typedef RowStamp = ({DateTime? updatedAt, bool? dirty, DateTime? deletedAt});

class HiveService {
  static const String trainingBlocksBox = 'training_blocks';
  static const String trainingWeeksBox = 'training_weeks';
  static const String workoutProgressBox = 'workout_progress';
  static const String trainingOperationsBox = 'training_operations';

  static Future<void> openTrainingBoxes() async {
    if (!Hive.isAdapterRegistered(8)) {
      Hive.registerAdapter(TrainingBlockAdapter());
    }
    if (!Hive.isAdapterRegistered(9)) {
      Hive.registerAdapter(TrainingWeekAdapter());
    }
    if (!Hive.isAdapterRegistered(10)) {
      Hive.registerAdapter(WorkoutProgressAdapter());
    }
    await Hive.openBox<TrainingBlock>(trainingBlocksBox);
    await Hive.openBox<TrainingWeek>(trainingWeeksBox);
    await Hive.openBox<WorkoutProgress>(workoutProgressBox);
    await Hive.openBox<dynamic>(trainingOperationsBox);
    await ExerciseCatalog.open();
  }

  static TrainingBlock? getTrainingBlockById(String id) =>
      Hive.box<TrainingBlock>(trainingBlocksBox).get(id);
  static TrainingWeek? getTrainingWeekById(String id) =>
      Hive.box<TrainingWeek>(trainingWeeksBox).get(id);
  static WorkoutProgress? getWorkoutProgressById(String id) =>
      Hive.box<WorkoutProgress>(workoutProgressBox).get(id);

  static List<Split> getAllSplitsRaw() => _splitsBox.values.toList();

  static List<TrainingBlock> getAllTrainingBlocksRaw() =>
      Hive.isBoxOpen(trainingBlocksBox)
          ? Hive.box<TrainingBlock>(trainingBlocksBox).values.toList()
          : [];
  static List<TrainingWeek> getAllTrainingWeeksRaw() =>
      Hive.isBoxOpen(trainingWeeksBox)
          ? Hive.box<TrainingWeek>(trainingWeeksBox).values.toList()
          : [];
  static List<WorkoutProgress> getAllWorkoutProgressRaw() =>
      Hive.isBoxOpen(workoutProgressBox)
          ? Hive.box<WorkoutProgress>(workoutProgressBox).values.toList()
          : [];

  static List<TrainingBlock> blocksForSplit(String splitId) =>
      getAllTrainingBlocksRaw()
          .where((b) => b.splitId == splitId && b.deletedAt == null)
          .toList()
        ..sort((a, b) {
          final order = a.position.compareTo(b.position);
          return order == 0 ? a.id.compareTo(b.id) : order;
        });
  static List<TrainingWeek> startingWeeksForBlock(
    String splitId,
    String blockId,
  ) {
    final block = getTrainingBlockById(blockId);
    if (block == null || block.splitId != splitId || block.deletedAt != null) {
      return [];
    }
    return plannedTrainingWeeks(block, weeksForBlock(splitId, blockId));
  }

  static List<TrainingWeek> weeksForBlock(String splitId, String blockId) =>
      getAllTrainingWeeksRaw()
          .where(
            (w) =>
                w.splitId == splitId &&
                w.blockId == blockId &&
                w.deletedAt == null,
          )
          .toList()
        ..sort((a, b) {
          final order = a.number.compareTo(b.number);
          return order == 0 ? a.id.compareTo(b.id) : order;
        });
  static WorkoutProgress? progressForPlan(String splitId, String planId) {
    for (final p in getAllWorkoutProgressRaw()) {
      if (p.splitId == splitId && p.planId == planId && p.deletedAt == null) {
        return p;
      }
    }
    return null;
  }

  static List<WorkoutSession> sessionsForPlanWeek(
    String splitId,
    String planId,
    String weekId,
  ) =>
      getSessions(
        splitId: splitId,
      ).where((s) => s.planId == planId && s.trainingWeekId == weekId).toList();

  static Future<void> putTrainingBlockRaw(TrainingBlock block) =>
      Hive.box<TrainingBlock>(trainingBlocksBox).put(block.id, block);
  static Future<void> putTrainingWeekRaw(TrainingWeek week) =>
      Hive.box<TrainingWeek>(trainingWeeksBox).put(week.id, week);
  static Future<void> putWorkoutProgressRaw(WorkoutProgress progress) =>
      Hive.box<WorkoutProgress>(workoutProgressBox).put(progress.id, progress);

  /// Caller owns the existing mutation gate. Persist a fixed relabel intent
  /// before the week changes, so startup can finish all display snapshots.
  static Future<void> persistTrainingWeekRebase(
    TrainingWeek target, {
    required String? ownerId,
  }) async {
    await recoverTrainingWeekRebase(ownerId: ownerId);
    final current = getTrainingWeekById(target.id);
    if (current == null ||
        current.userId != ownerId ||
        target.userId != ownerId ||
        current.splitId != target.splitId ||
        current.blockId != target.blockId) {
      throw StateError('The rebased week is unavailable in this account.');
    }
    if (current.number == target.number) {
      await putTrainingWeekRaw(target);
      return;
    }
    final operations = Hive.box<dynamic>(trainingOperationsBox);
    await operations.put('weekRebase', {
      'ownerId': ownerId,
      'previousNumber': current.number,
      'week': target.toJson(),
      'dirty': target.dirty,
    });
    await operations.flush();
    await recoverTrainingWeekRebase(ownerId: ownerId);
  }

  static Future<void> recoverTrainingWeekRebase({
    required String? ownerId,
  }) async {
    final operations = Hive.box<dynamic>(trainingOperationsBox);
    final raw = operations.get('weekRebase');
    if (raw == null) return;
    final intent = Map<String, dynamic>.from(raw as Map);
    if (intent['ownerId'] != ownerId) {
      throw StateError('Pending week rebase belongs to another account.');
    }
    final target = TrainingWeek.fromJson(
      Map<String, dynamic>.from(intent['week'] as Map),
    ).copyWith(dirty: intent['dirty'] as bool?);
    final current = getTrainingWeekById(target.id);
    if (current == null ||
        current.userId != ownerId ||
        target.userId != ownerId ||
        current.splitId != target.splitId ||
        current.blockId != target.blockId ||
        (current.number != intent['previousNumber'] &&
            current.number != target.number)) {
      throw StateError(
        'The pending week rebase conflicts with saved structure.',
      );
    }
    // A later durable deletion wins; recovery never revives a parent or week.
    final value =
        current.deletedAt != null && target.deletedAt == null
            ? current
            : target;
    final split = getSplitById(value.splitId);
    final block = getTrainingBlockById(value.blockId);
    if (split == null ||
        block == null ||
        split.userId != ownerId ||
        block.userId != ownerId ||
        block.splitId != value.splitId) {
      throw StateError('The pending rebase parent is unavailable.');
    }
    await putTrainingWeekRaw(value);
    await Hive.box<TrainingWeek>(trainingWeeksBox).flush();
    // Re-read current rows so an unrelated saved edit is never overwritten by
    // recovery. Only the display snapshot changes; IDs, sets and timers stay.
    for (final session in getAllSessionsRaw().where(
      (s) => s.trainingWeekId == value.id && s.weekNumber != value.number,
    )) {
      if (session.userId != ownerId || session.splitId != value.splitId) {
        throw StateError('A pending session rebase has conflicting ownership.');
      }
      await putSessionRaw(
        session.copyWith(weekNumber: value.number, dirty: true),
      );
    }
    await _sessionsBox.flush();
    await operations.delete('weekRebase');
    await operations.flush();
  }

  static List<SplitPreference> getAllSplitPreferencesRaw() =>
      _splitPreferencesBox.values.toList();

  static TrainingBlockGraph readTrainingGraph({required String? ownerId}) =>
      TrainingBlockGraph(
        ownerId: ownerId,
        activeSplitId: getActiveSplitId(ownerId),
        splits: getAllSplitsRaw(),
        plans: getAllPlansRaw(),
        sessions: getAllSessionsRaw(),
        blocks: getAllTrainingBlocksRaw(),
        weeks: getAllTrainingWeeksRaw(),
        progress: getAllWorkoutProgressRaw(),
        exerciseDefinitions: ExerciseCatalog.stored,
      );

  static Future<void> flushAllWorkoutData() async {
    await flushTrainingData();
    await _plansBox.flush();
    await _splitsBox.flush();
    await _splitPreferencesBox.flush();
    if (Hive.isBoxOpen(ExerciseCatalog.boxName)) {
      await Hive.box<dynamic>(ExerciseCatalog.boxName).flush();
    }
  }

  static Future<void> setActiveSplitForRecovery(
    String owner,
    String id,
    DateTime updatedAt,
  ) => putSplitPreferenceRaw(
    SplitPreference(
      userId: owner,
      activeSplitId: id,
      updatedAt: updatedAt,
      dirty: true,
    ),
  );

  static String validateTrainingName(String value) {
    final name = value.trim();
    if (name.isEmpty || name.length > 40) {
      throw ArgumentError('Use a block name of 1–40 characters.');
    }
    return name;
  }

  static Split validateTrainingSplit(String splitId, String? ownerId) {
    final split = getSplitById(splitId);
    if (split == null || split.deletedAt != null || split.userId != ownerId) {
      throw StateError('The split is unavailable in this account.');
    }
    return split;
  }

  static TrainingBlock validateTrainingBlock(
    String splitId,
    String blockId,
    String? ownerId,
  ) {
    validateTrainingSplit(splitId, ownerId);
    final block = Hive.box<TrainingBlock>(trainingBlocksBox).get(blockId);
    if (block == null ||
        block.deletedAt != null ||
        block.splitId != splitId ||
        block.userId != ownerId) {
      throw StateError('The training block is unavailable.');
    }
    return block;
  }

  /// A deliberately small roll-forward record: fixed IDs survive process death
  /// between the block and week writes. The caller already owns the mutation gate.
  static Future<void> persistTrainingCreation(
    TrainingBlock block,
    List<TrainingWeek> weeks,
  ) async {
    final box = Hive.box<dynamic>(trainingOperationsBox);
    final pending = box.get('create');
    if (pending != null) {
      final map = Map<String, dynamic>.from(pending as Map);
      if (map['ownerId'] != block.userId ||
          (map['block'] as Map)['splitId'] != block.splitId) {
        throw StateError('Finish the pending block creation first.');
      }
      await recoverTrainingOperation(ownerId: block.userId);
      return;
    }
    await box.put('create', {
      'ownerId': block.userId,
      'block': block.toJson(),
      'weeks': weeks.map((w) => w.toJson()).toList(),
    });
    await box.flush();
    await recoverTrainingOperation(ownerId: block.userId);
  }

  /// Finish earlier structural intents before composing another local batch.
  /// Callers already hold the exclusive mutation gate.
  static Future<void> recoverTrainingOperations({
    required String? ownerId,
  }) async {
    await recoverTrainingWeekRebase(ownerId: ownerId);
    await recoverTrainingOperation(ownerId: ownerId);
    await TrainingBlockRestore().recoverAddition(ownerId: ownerId);
    await WorkoutProgressionService.recoverBoundaryUnderGate(ownerId: ownerId);
  }

  static Future<TrainingBlock?> recoverTrainingOperation({
    required String? ownerId,
  }) async {
    final operations = Hive.box<dynamic>(trainingOperationsBox);
    final raw = operations.get('create');
    if (raw == null) return null;
    final map = Map<String, dynamic>.from(raw as Map);
    if (map['ownerId'] != ownerId) {
      throw StateError('Pending creation belongs to a different account.');
    }
    final block = TrainingBlock.fromJson(
      Map<String, dynamic>.from(map['block'] as Map),
    );
    validateTrainingSplit(block.splitId, ownerId);
    final existing = Hive.box<TrainingBlock>(trainingBlocksBox).get(block.id);
    if (existing?.deletedAt != null) {
      throw StateError('A deleted block cannot be restored.');
    }
    if (existing == null) {
      await putTrainingBlockRaw(block.copyWith(dirty: true));
    }
    for (final rawWeek in map['weeks'] as List) {
      final week = TrainingWeek.fromJson(
        Map<String, dynamic>.from(rawWeek as Map),
      );
      final saved = Hive.box<TrainingWeek>(trainingWeeksBox).get(week.id);
      if (saved?.deletedAt != null) {
        throw StateError('A deleted week cannot be restored.');
      }
      if (saved == null) await putTrainingWeekRaw(week.copyWith(dirty: true));
    }
    await flushTrainingData();
    await operations.delete('create');
    await operations.flush();
    return Hive.box<TrainingBlock>(trainingBlocksBox).get(block.id);
  }

  static Future<void> flushTrainingData() async {
    await Hive.box<TrainingBlock>(trainingBlocksBox).flush();
    await Hive.box<TrainingWeek>(trainingWeeksBox).flush();
    await Hive.box<WorkoutProgress>(workoutProgressBox).flush();
    await _sessionsBox.flush();
  }

  static Future<void> clearTrainingOperations() async {
    if (Hive.isBoxOpen(trainingOperationsBox)) {
      final box = Hive.box<dynamic>(trainingOperationsBox);
      await box.clear();
      await box.flush();
    }
  }

  static Future<void> clearTrainingData() async {
    if (Hive.isBoxOpen(trainingBlocksBox)) {
      await Hive.box<TrainingBlock>(trainingBlocksBox).clear();
    }
    if (Hive.isBoxOpen(trainingWeeksBox)) {
      await Hive.box<TrainingWeek>(trainingWeeksBox).clear();
    }
    if (Hive.isBoxOpen(workoutProgressBox)) {
      await Hive.box<WorkoutProgress>(workoutProgressBox).clear();
    }
    if (Hive.isBoxOpen(trainingOperationsBox)) {
      await Hive.box<dynamic>(trainingOperationsBox).clear();
    }
  }

  static const String plansBox = 'workout_plans';
  static const String sessionsBox = 'workout_sessions';
  static const String splitsBox = 'splits';
  static const String splitPreferencesBox = 'split_preferences';
  static const _uuid = Uuid();

  static bool get _boxesOpen =>
      Hive.isBoxOpen(plansBox) &&
      Hive.isBoxOpen(sessionsBox) &&
      Hive.isBoxOpen(splitsBox) &&
      Hive.isBoxOpen(splitPreferencesBox) &&
      Hive.isBoxOpen(trainingBlocksBox) &&
      Hive.isBoxOpen(trainingWeeksBox) &&
      Hive.isBoxOpen(workoutProgressBox) &&
      Hive.isBoxOpen(trainingOperationsBox) &&
      Hive.isBoxOpen(ExerciseCatalog.boxName);

  static Future<void> init() async {
    if (_boxesOpen) return;
    await openBoxes();
    await _migrateToIdKeys();
  }

  /// Opens every box without the id-key migration, which reads the
  /// [RecoveryLedger]: for exporting a backup when that record can't be read.
  static Future<void> openBoxes() async {
    if (_boxesOpen) return;
    await Hive.initFlutter();

    if (!Hive.isAdapterRegistered(SetAdapter().typeId)) {
      Hive.registerAdapter(SetAdapter());
    }
    if (!Hive.isAdapterRegistered(SetTemplateAdapter().typeId)) {
      Hive.registerAdapter(SetTemplateAdapter());
    }
    if (!Hive.isAdapterRegistered(ExerciseAdapter().typeId)) {
      Hive.registerAdapter(ExerciseAdapter());
    }
    if (!Hive.isAdapterRegistered(ExerciseTemplateAdapter().typeId)) {
      Hive.registerAdapter(ExerciseTemplateAdapter());
    }
    if (!Hive.isAdapterRegistered(WorkoutPlanAdapter().typeId)) {
      Hive.registerAdapter(WorkoutPlanAdapter());
    }
    if (!Hive.isAdapterRegistered(WorkoutSessionAdapter().typeId)) {
      Hive.registerAdapter(WorkoutSessionAdapter());
    }
    if (!Hive.isAdapterRegistered(TrainingBlockAdapter().typeId)) {
      Hive.registerAdapter(TrainingBlockAdapter());
    }
    if (!Hive.isAdapterRegistered(TrainingWeekAdapter().typeId)) {
      Hive.registerAdapter(TrainingWeekAdapter());
    }
    if (!Hive.isAdapterRegistered(WorkoutProgressAdapter().typeId)) {
      Hive.registerAdapter(WorkoutProgressAdapter());
    }
    if (!Hive.isAdapterRegistered(SplitAdapter().typeId)) {
      Hive.registerAdapter(SplitAdapter());
    }
    if (!Hive.isAdapterRegistered(SplitPreferenceAdapter().typeId)) {
      Hive.registerAdapter(SplitPreferenceAdapter());
    }

    // Together, so launch waits for the slowest file rather than all nine in
    // turn.
    await Future.wait([
      Hive.openBox<WorkoutPlan>(plansBox),
      Hive.openBox<WorkoutSession>(sessionsBox),
      Hive.openBox<Split>(splitsBox),
      Hive.openBox<SplitPreference>(splitPreferencesBox),
      Hive.openBox<TrainingBlock>(trainingBlocksBox),
      Hive.openBox<TrainingWeek>(trainingWeeksBox),
      Hive.openBox<WorkoutProgress>(workoutProgressBox),
      Hive.openBox<dynamic>(trainingOperationsBox),
      ExerciseCatalog.open(),
    ]);
  }

  static Box<WorkoutPlan> get _plansBox => Hive.box<WorkoutPlan>(plansBox);
  static Box<WorkoutSession> get _sessionsBox =>
      Hive.box<WorkoutSession>(sessionsBox);
  static Box<Split> get _splitsBox => Hive.box<Split>(splitsBox);
  static Box<SplitPreference> get _splitPreferencesBox =>
      Hive.box<SplitPreference>(splitPreferencesBox);

  // ---------------------------------------------------------------------------
  // Split workspace operations
  // ---------------------------------------------------------------------------
  static List<Split> getSplits() =>
      _splitsBox.values.where((s) => s.deletedAt == null).toList()
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  static Split? getSplitById(String id) => _splitsBox.get(id);

  static SplitPreference? getSplitPreference(String userId) =>
      _splitPreferencesBox.get(userId);

  /// Where [owner]'s active split is filed: the account's id, or
  /// [kLocalPreferenceKey] when there is no account (local-only use and the
  /// offline-only build).
  static String preferenceKey(String? owner) => owner ?? kLocalPreferenceKey;

  /// [owner]'s active split, or the first live split when it has none.
  static String? getActiveSplitId(String? owner) {
    final preference = getSplitPreference(preferenceKey(owner));
    final split =
        preference == null ? null : getSplitById(preference.activeSplitId);
    if (split != null && split.deletedAt == null) return split.id;
    final splits = getSplits();
    return splits.isEmpty ? null : splits.first.id;
  }

  static Future<void> ensureOfflineSplitWorkspace() async {
    final splits = getSplits();
    if (splits.isEmpty) {
      final now = SyncClock.now();
      final id = _uuid.v4();
      await putSplitRaw(
        Split(
          id: id,
          name: 'My Split',
          createdAt: now,
          updatedAt: now,
          dirty: true,
        ),
      );
    }
    final active = getSplits().first.id;
    for (final plan in getAllPlansRaw().where((p) => p.splitId == null)) {
      plan.splitId = active;
      await putPlanRaw(plan);
    }
    for (final session in getAllSessionsRaw().where((s) => s.splitId == null)) {
      session.splitId =
          session.planId == null
              ? active
              : getPlanById(session.planId!)?.splitId ?? active;
      await putSessionRaw(session);
    }
  }

  static Future<void> ensureSplitWorkspace(
    String userId, {
    bool provisional = false,
  }) async {
    final now = SyncClock.now();
    final prefs = await SharedPreferences.getInstance();
    final needsMigration =
        !await RecoveryLedger.isDone(OwnerStep.splitScopeBackedUp, userId);
    if (needsMigration) {
      await prefs.setString(
        'split_scope_backup_plans_$userId',
        jsonEncode(_plansBox.values.map((plan) => plan.toJson()).toList()),
      );
      await prefs.setString(
        'split_scope_backup_sessions_$userId',
        jsonEncode(
          _sessionsBox.values.map((session) => session.toJson()).toList(),
        ),
      );
    }
    var activeSplits = getSplits();
    if (activeSplits.isEmpty) {
      final defaultId = defaultSplitIdForUser(userId);
      final existing = getSplitById(defaultId);
      if (existing == null) {
        final split = Split(
          id: defaultId,
          name: 'My Split',
          userId: userId,
          createdAt: now,
          // A first-adoption workspace may be created while fully offline.
          // Leave its timestamp unset so an existing server copy of the
          // deterministic default split wins the first reconciliation.
          updatedAt: provisional ? null : now,
          dirty: true,
        );
        await _splitsBox.put(split.id, split);
      }
      activeSplits = getSplits();
    }
    if (activeSplits.isEmpty) return;

    var activeId = getActiveSplitId(userId);
    activeId ??= activeSplits.first.id;
    final preference = getSplitPreference(userId);
    if (preference == null || preference.activeSplitId != activeId) {
      await putSplitPreference(
        SplitPreference(
          userId: userId,
          activeSplitId: activeId,
          updatedAt: provisional ? null : now,
          dirty: true,
        ),
      );
    }

    for (final plan in _plansBox.values.where((p) => p.splitId == null)) {
      plan.splitId = activeId;
      plan.userId ??= userId;
      plan.updatedAt ??= now;
      plan.dirty = true;
      await _plansBox.put(plan.id, plan);
    }
    for (final session in _sessionsBox.values.where((s) => s.splitId == null)) {
      final plan = session.planId == null ? null : getPlanById(session.planId!);
      session.splitId = plan?.splitId ?? activeId;
      session.userId ??= userId;
      session.updatedAt ??= now;
      session.dirty = true;
      await _sessionsBox.put(session.id, session);
    }
    if (needsMigration) {
      await RecoveryLedger.markDone(OwnerStep.splitScopeBackedUp, userId);
    }
  }

  static Future<void> upsertSplit(Split split) async {
    final now = SyncClock.now();
    final value = split.copyWith(updatedAt: now, dirty: true);
    await _splitsBox.put(value.id, value);
  }

  static Future<void> putSplitRaw(Split split) =>
      _splitsBox.put(split.id, split);

  static Future<void> putSplitPreference(SplitPreference preference) =>
      _splitPreferencesBox.put(preference.userId, preference);

  static Future<void> putSplitPreferenceRaw(SplitPreference preference) =>
      _splitPreferencesBox.put(preference.userId, preference);

  static List<Split> getDirtySplits({required bool deleted}) =>
      _splitsBox.values
          .where((s) => s.dirty == true && (s.deletedAt != null) == deleted)
          .toList();

  static List<SplitPreference> getDirtySplitPreferences() =>
      _splitPreferencesBox.values.where((p) => p.dirty == true).toList();

  static Future<void> clearSplitDirty(String id) async {
    final split = getSplitById(id);
    if (split == null) return;
    split.dirty = false;
    await _splitsBox.put(id, split);
  }

  static Future<void> clearSplitPreferenceDirty(String userId) async {
    final preference = getSplitPreference(userId);
    if (preference == null) return;
    preference.dirty = false;
    await _splitPreferencesBox.put(userId, preference);
  }

  static Future<void> setActiveSplit(String? owner, String splitId) async {
    final split = getSplitById(splitId);
    if (split == null || split.deletedAt != null) {
      throw StateError('The selected split is unavailable.');
    }
    await putSplitPreference(
      SplitPreference(
        userId: preferenceKey(owner),
        activeSplitId: splitId,
        updatedAt: SyncClock.now(),
        dirty: true,
      ),
    );
  }

  static Future<void> softDeleteSplit({
    required String? userId,
    required String splitId,
    required String replacementSplitId,
  }) => SyncService.instance.runExclusiveLocalMutation(
    () => softDeleteSplitUnderGate(
      userId: userId,
      splitId: splitId,
      replacementSplitId: replacementSplitId,
    ),
  );

  /// [softDeleteSplit] for a caller that already holds the mutation gate.
  static Future<void> softDeleteSplitUnderGate({
    required String? userId,
    required String splitId,
    required String replacementSplitId,
  }) async {
    if (splitId == replacementSplitId) {
      throw StateError('Choose a different replacement split.');
    }
    await recoverTrainingOperations(ownerId: userId);
    final active = getSplits();
    if (active.length <= 1) {
      throw StateError('The last split cannot be deleted.');
    }
    if (getSplitPreference(preferenceKey(userId))?.activeSplitId == splitId) {
      await setActiveSplit(userId, replacementSplitId);
    }
    // The parent is the durable deletion intent. Startup can finish every
    // descendant after any individual write, without reviving old identities.
    final now = SyncClock.now();
    final split = getSplitById(splitId);
    if (split != null) {
      split.deletedAt = now;
      split.updatedAt = now;
      split.dirty = true;
      await _splitsBox.put(splitId, split);
    }
    for (final plan in _plansBox.values.where(
      (p) => p.splitId == splitId && p.deletedAt == null,
    )) {
      plan.deletedAt = now;
      plan.updatedAt = now;
      plan.dirty = true;
      await _plansBox.put(plan.id, plan);
    }
    for (final session in _sessionsBox.values.where(
      (s) => s.splitId == splitId && s.deletedAt == null,
    )) {
      session.deletedAt = now;
      session.updatedAt = now;
      session.dirty = true;
      await _sessionsBox.put(session.id, session);
    }
    for (final b in getAllTrainingBlocksRaw().where(
      (b) => b.splitId == splitId && b.deletedAt == null,
    )) {
      await putTrainingBlockRaw(
        b.copyWith(deletedAt: now, updatedAt: now, dirty: true),
      );
    }
    for (final w in getAllTrainingWeeksRaw().where(
      (w) => w.splitId == splitId && w.deletedAt == null,
    )) {
      await putTrainingWeekRaw(
        w.copyWith(deletedAt: now, updatedAt: now, dirty: true),
      );
    }
    for (final p in getAllWorkoutProgressRaw().where(
      (p) => p.splitId == splitId && p.deletedAt == null,
    )) {
      await putWorkoutProgressRaw(
        p.copyWith(deletedAt: now, updatedAt: now, dirty: true),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // ONE-SHOT MIGRATION: int-keyed (box.add) -> id-keyed (box.put(id)) records,
  // backfill sync metadata, backfill session.planId from planName. Runs once,
  // recorded in the RecoveryLedger. Writes a JSON safety backup first.
  // ---------------------------------------------------------------------------
  /// [_migrateToIdKeys], which [init] runs, for tests that open boxes
  /// themselves.
  @visibleForTesting
  static Future<void> debugMigrateToIdKeys() => _migrateToIdKeys();

  static Future<void> _migrateToIdKeys() async {
    if (await RecoveryLedger.idKeysMigrated()) return;
    final prefs = await SharedPreferences.getInstance();

    try {
      final now = DateTime.now();

      // Safety backup (recovery net) BEFORE we clear/re-key anything.
      final plansBackup = _plansBox.values.map((p) => p.toJson()).toList();
      final sessionsBackup =
          _sessionsBox.values.map((s) => s.toJson()).toList();
      await prefs.setString('idkey_backup_plans', jsonEncode(plansBackup));
      await prefs.setString(
        'idkey_backup_sessions',
        jsonEncode(sessionsBackup),
      );

      // Plans: assign ids/meta, then re-key by id (iteration order preserved).
      final planValues = _plansBox.values.toList();
      final plansById = <String, WorkoutPlan>{};
      for (final p in planValues) {
        p.id ??= _uuid.v4();
        p.updatedAt ??= now;
        p.dirty = true;
        plansById[p.id!] = p;
      }
      await _plansBox.clear();
      await _plansBox.putAll(plansById);

      final planIdByName = <String, String>{
        for (final p in plansById.values) p.name.toLowerCase(): p.id!,
      };

      // Sessions: assign ids/meta, backfill planId, then re-key by id.
      final sessionValues = _sessionsBox.values.toList();
      final sessionsById = <String, WorkoutSession>{};
      for (final s in sessionValues) {
        s.id ??= _uuid.v4();
        s.updatedAt ??= now;
        s.dirty = true;
        s.planId ??= planIdByName[s.planName.toLowerCase()];
        sessionsById[s.id!] = s;
      }
      await _sessionsBox.clear();
      await _sessionsBox.putAll(sessionsById);

      await RecoveryLedger.markIdKeysMigrated();
      // ignore: avoid_print
      print(
        'id-key migration OK: '
        '${plansById.length} plans, ${sessionsById.length} sessions.',
      );
    } catch (e) {
      // Leave existing data intact; flag stays false so it retries next launch.
      // ignore: avoid_print
      print('id-key migration FAILED (will retry next launch): $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Plan operations (id-based)
  // ---------------------------------------------------------------------------
  /// UI-facing list: tombstones (deletedAt != null) are hidden.
  static List<WorkoutPlan> getPlans({String? splitId}) {
    final plans =
        _plansBox.values
            .where(
              (p) =>
                  p.deletedAt == null &&
                  (splitId == null || p.splitId == splitId),
            )
            .toList();
    final indexed = plans.indexed.toList();
    indexed.sort((a, b) {
      final aPosition = a.$2.position;
      final bPosition = b.$2.position;
      if (aPosition == null && bPosition == null) {
        return a.$1.compareTo(b.$1);
      }
      if (aPosition == null) return 1;
      if (bPosition == null) return -1;
      final positionOrder = aPosition.compareTo(bPosition);
      if (positionOrder != 0) return positionOrder;
      return (a.$2.id ?? '').compareTo(b.$2.id ?? '');
    });
    return indexed.map((entry) => entry.$2).toList();
  }

  /// Returns a plan by id INCLUDING tombstones (get-by-key ignores deletedAt).
  static WorkoutPlan? getPlanById(String id) => _plansBox.get(id);

  static Future<void> createPlan(WorkoutPlan plan, {String? startingWeekId}) =>
      SyncService.instance.runExclusiveLocalMutation(() async {
        if (plan.splitId == null || !Hive.isBoxOpen(splitsBox)) {
          await upsertPlan(plan);
          return;
        }
        final split = getSplitById(plan.splitId!);
        if (split == null ||
            split.deletedAt != null ||
            (plan.userId != null && plan.userId != split.userId)) {
          throw StateError('The plan split is unavailable.');
        }
        plan.id ??= _uuid.v4();
        // Anything interrupted is finished before the rows are read, so what
        // is added below is added to all of them.
        await TrainingBlockRestore().recover(ownerId: split.userId);
        await recoverTrainingOperations(ownerId: split.userId);
        if (getPlanById(plan.id!) != null) {
          throw StateError('The plan already exists.');
        }
        plan.userId = split.userId;
        plan.updatedAt = SyncClock.now();
        plan.dirty = true;
        final before = readTrainingGraph(ownerId: split.userId);
        final stored = before.isOwned ? before : before.ownedBy(split.userId);
        var input = stored
            .copyWith(plans: [...stored.plans, plan])
            .ensureNewStructure(split.id);
        // The split's first plan turns its bootstrap Block 1 (one week) into
        // a block of the default length, as a new split's Block 1 is.
        if (stored.hasUntouchedBootstrapBlock(split.id)) {
          input = input.withInitialBlockLength(split.id, kDefaultBlockWeeks);
        }
        var graph = TrainingBlockMigration.prepareGraph(
          rescue: TrainingBlockMigration.rescueAvailableFor(split.userId),
          input,
        );
        graph = graph.explicitPlanRevisions({plan.id!});
        if (startingWeekId != null) {
          graph = graph.withStartingWeek(plan.id!, startingWeekId);
        }
        await TrainingBlockRestore().addUnderGate(before: before, graph: graph);
      });

  static bool _exerciseOwnerCurrent(String? splitId, String? owner) {
    if (splitId == null || !Hive.isBoxOpen(splitsBox)) return true;
    final split = getSplitById(splitId);
    return split != null && split.deletedAt == null && split.userId == owner;
  }

  /// Saves an edited plan. [onto] combines it with the stored plan as it is at
  /// the moment of the write: a sync may have replaced or deleted that since
  /// the edit began, and nothing can come between the two. It may refuse by
  /// throwing.
  static Future<void> upsertPlan(
    WorkoutPlan plan, {
    WorkoutPlan Function(WorkoutPlan plan, WorkoutPlan? stored)? onto,
  }) async {
    plan.id ??= _uuid.v4();
    if (plan.userId == null &&
        plan.splitId != null &&
        Hive.isBoxOpen(splitsBox)) {
      plan.userId = getSplitById(plan.splitId!)?.userId;
    }
    plan = plan.copyWith(
      exercises: [
        for (final e in plan.exercises)
          e.copyWith(
            exerciseId: await ExerciseCatalog.ensure(
              e.name,
              exerciseId: e.exerciseId,
              userId: plan.userId,
              isCurrent: () => _exerciseOwnerCurrent(plan.splitId, plan.userId),
            ),
          ),
      ],
    );
    if (plan.splitId != null && Hive.isBoxOpen(splitsBox)) {
      final split = getSplitById(plan.splitId!);
      if (split == null ||
          split.deletedAt != null ||
          (plan.userId != null && plan.userId != split.userId)) {
        throw StateError('The plan split is unavailable in this account.');
      }
      plan.userId = split.userId;
    }
    // No await from here to the write.
    if (onto != null) plan = onto(plan, getPlanById(plan.id!));
    plan.updatedAt = SyncClock.now();
    plan.dirty = true;
    await _plansBox.put(plan.id, plan);
  }

  /// Changes one stored plan as it is now, without saving any older copy of
  /// it. Throws when the plan is gone.
  static Future<void> editPlan(
    String id,
    WorkoutPlan Function(WorkoutPlan stored) change,
  ) async {
    final stored = getPlanById(id);
    if (stored == null || stored.deletedAt != null) {
      throw StateError('The plan was deleted.');
    }
    await _plansBox.put(
      id,
      change(stored)
        ..updatedAt = SyncClock.now()
        ..dirty = true,
    );
  }

  /// Saves a split's display order, plan IDs first to last, as one Hive batch.
  /// Only the position of a plan that moved is written, onto the plan as it
  /// is stored now.
  static Future<void> savePlanOrder(List<String> ids) async {
    final now = SyncClock.now();
    final updates = <String, WorkoutPlan>{};
    for (final (index, id) in ids.indexed) {
      final stored = getPlanById(id);
      if (stored == null ||
          stored.deletedAt != null ||
          stored.position == index) {
        continue;
      }
      updates[id] =
          stored.copyWith(position: index)
            ..updatedAt = now
            ..dirty = true;
    }
    await _plansBox.putAll(updates);
  }

  /// Raw primitives used by the preset installer while sync is gated.
  static Future<void> putPlansRaw(Map<String, WorkoutPlan> plans) =>
      _plansBox.putAll(plans);

  static Future<void> deletePlansRaw(Iterable<String> ids) =>
      _plansBox.deleteAll(ids);

  static Future<void> deleteSplitRaw(String id) => _splitsBox.delete(id);

  static Future<void> deleteSplitPreferenceRaw(String userId) =>
      _splitPreferencesBox.delete(userId);

  static Future<void> softDeletePlan(String id) =>
      SyncService.instance.runExclusiveLocalMutation(() async {
        final plan = getPlanById(id);
        if (plan == null) return;
        final now = plan.deletedAt ?? SyncClock.now();
        if (plan.deletedAt == null) {
          await putPlanRaw(
            plan.copyWith(deletedAt: now, updatedAt: now, dirty: true),
          );
        }
        await tombstonePlanProgress(id, now);
      });

  static Future<void> tombstonePlanProgress(String planId, DateTime now) async {
    for (final p in getAllWorkoutProgressRaw().where(
      (p) => p.planId == planId && p.deletedAt == null,
    )) {
      await putWorkoutProgressRaw(
        p.copyWith(deletedAt: now, updatedAt: now, dirty: true),
      );
    }
  }

  /// How many times every session was read and sorted. A test counts it to
  /// prove that logging a set does not rescan the history.
  @visibleForTesting
  static int sessionScans = 0;

  static List<WorkoutSession> getSessions({String? splitId}) {
    sessionScans++;
    return _sessionsBox.values
        .where(
          (s) =>
              s.deletedAt == null && (splitId == null || s.splitId == splitId),
        )
        .toList()
      ..sort(compareNewestFirst);
  }

  /// User-facing history. Drafts remain available through [getSessions] for
  /// sync, backup, restoration, and split cleanup.
  static List<WorkoutSession> getCompletedSessions({String? splitId}) =>
      getSessions(
        splitId: splitId,
      ).where((session) => session.isCompleted).toList();

  /// There may be only one running timer account-wide, across all splits.
  /// Exact, for a decision such as starting another timer. Listeners follow
  /// [liveSessionIndex] instead.
  static WorkoutSession? getRunningSession({String? excludingId}) {
    sessionScans++;
    return LiveSessions.running(
      _sessionsBox.values.where(LiveSessions.isOpen),
      excludingId: excludingId,
    );
  }

  /// How long a paused workout still counts as in progress.
  static const Duration livePauseWindow = LiveSessions.pauseWindow;

  /// The workout the user is in the middle of, for the shell's resume strip:
  /// the running timer if there is one, otherwise the most recently started
  /// paused workout from within [livePauseWindow]. Account-wide, like
  /// [getRunningSession], because resuming switches to the workout's split.
  /// A full read; widgets that follow it use [liveSessionIndex].
  static WorkoutSession? getLiveSession({DateTime? now}) {
    sessionScans++;
    return LiveSessions.live(
      _sessionsBox.values.where(LiveSessions.isOpen),
      now: now,
    );
  }

  static LiveSessionIndex? _liveIndex;

  /// The one place a widget learns which workout is live. It scans once and
  /// then follows the box a row at a time, so it stays cheap as history grows.
  /// A new index replaces it when the sessions box is replaced.
  static LiveSessionIndex liveSessionIndex() {
    final box = _sessionsBox;
    final index = _liveIndex;
    if (index != null && identical(index.box, box) && box.isOpen) return index;
    index?.dispose();
    return _liveIndex = LiveSessionIndex(box, isStranded: planWasDeleted);
  }

  /// Whether [session]'s plan was deleted, which leaves it no workout screen
  /// to open in.
  static bool planWasDeleted(WorkoutSession session) {
    final planId = session.planId;
    return planId != null && getPlanById(planId)?.deletedAt != null;
  }

  /// Fires on every session write, including sync pulls and completion, which
  /// do not all go through [WorkoutSessionProvider].
  static ValueListenable<Box<WorkoutSession>> sessionsListenable() =>
      _sessionsBox.listenable();

  static WorkoutSession? getSessionById(String id) => _sessionsBox.get(id);

  static Future<void> upsertSession(WorkoutSession session) async {
    session.id ??= _uuid.v4();
    if (session.userId == null &&
        session.splitId != null &&
        Hive.isBoxOpen(splitsBox)) {
      session.userId = getSplitById(session.splitId!)?.userId;
    }
    session = session.copyWith(
      exercises: [
        for (final e in session.exercises)
          e.copyWith(
            exerciseId: await ExerciseCatalog.ensure(
              e.name,
              exerciseId: e.exerciseId,
              userId: session.userId,
              isCurrent:
                  () => _exerciseOwnerCurrent(session.splitId, session.userId),
            ),
          ),
      ],
    );
    final saved = session.id == null ? null : getSessionById(session.id!);
    if ((saved?.isCompleted == true && !session.isCompleted) ||
        (saved?.deletedAt != null && session.deletedAt == null)) {
      throw StateError(
        'The saved workout was already logged or deleted. Open its saved result.',
      );
    }
    if (saved?.completionTransition != null) {
      if (saved!.trainingWeekId != session.trainingWeekId ||
          saved.planId != session.planId ||
          saved.splitId != session.splitId) {
        throw StateError('A completed workout cannot change training slots.');
      }
      session = session.copyWith(
        completionTransition: saved.completionTransition,
      );
    }
    if (session.splitId != null && Hive.isBoxOpen(splitsBox)) {
      final split = getSplitById(session.splitId!);
      if (split == null ||
          split.deletedAt != null ||
          (session.userId != null && session.userId != split.userId)) {
        throw StateError('The workout split is unavailable in this account.');
      }
      session.userId = split.userId;
    }
    int? canonicalWeekNumber;
    final weekId = session.trainingWeekId;
    if (weekId != null) {
      final week = getTrainingWeekById(weekId);
      final block = week == null ? null : getTrainingBlockById(week.blockId);
      if (week == null ||
          block == null ||
          week.deletedAt != null ||
          block.deletedAt != null ||
          week.splitId != session.splitId ||
          block.splitId != session.splitId ||
          week.userId != session.userId ||
          block.userId != session.userId) {
        throw StateError('The workout week is unavailable in this account.');
      }
      canonicalWeekNumber = week.number;
    }
    session.updatedAt = SyncClock.now();
    session.dirty = true;
    // Read the canonical label and enqueue this write without an intervening
    // await. The relabel writer likewise re-reads each row before its put, so
    // either ordering preserves the latest entered values and the stable link.
    await _sessionsBox.put(
      session.id,
      canonicalWeekNumber == null || canonicalWeekNumber == session.weekNumber
          ? session
          : session.copyWith(weekNumber: canonicalWeekNumber),
    );
  }

  static Future<void> softDeleteSession(String id) async {
    final s = _sessionsBox.get(id);
    if (s == null) return;
    final now = SyncClock.now();
    s.deletedAt = now;
    s.updatedAt = now;
    s.dirty = true;
    await _sessionsBox.put(id, s);
  }

  // ---------------------------------------------------------------------------
  // RAW accessors for the sync engine.
  // getAll*Raw: include tombstones (deletedAt != null) — sync must push deletes.
  // put*Raw: write WITHOUT touching dirty/updatedAt — used when applying a
  //          record pulled from the server (it is already authoritative).
  // ---------------------------------------------------------------------------
  static List<WorkoutPlan> getAllPlansRaw() => _plansBox.values.toList();

  static List<WorkoutSession> getAllSessionsRaw() {
    sessionScans++;
    return _sessionsBox.values.toList();
  }

  static List<WorkoutPlan> getDirtyPlans() =>
      _plansBox.values.where((p) => p.dirty == true).toList();

  static List<WorkoutSession> getDirtySessions() =>
      _sessionsBox.values.where((s) => s.dirty == true).toList();

  static Future<void> putPlanRaw(WorkoutPlan plan) async {
    await _plansBox.put(plan.id, plan);
  }

  static Future<void> putSessionRaw(WorkoutSession session) async {
    await _sessionsBox.put(session.id, session);
  }

  /// One Hive batch; the caller sets any sync metadata the rows need.
  static Future<void> putSessionsRaw(Map<String, WorkoutSession> sessions) =>
      _sessionsBox.putAll(sessions);

  /// Clear the dirty flag after a successful push, without bumping updatedAt.
  static Future<void> clearPlanDirty(String id) async {
    final p = _plansBox.get(id);
    if (p == null) return;
    p.dirty = false;
    await _plansBox.put(id, p);
  }

  static Future<void> clearSessionDirty(String id) async {
    final s = _sessionsBox.get(id);
    if (s == null) return;
    s.dirty = false;
    await _sessionsBox.put(id, s);
  }

  // ---------------------------------------------------------------------------
  // Historical analytics read completed sessions only. Plan/week restoration
  // below intentionally keeps using the all-session query so drafts reopen.
  // ---------------------------------------------------------------------------
  static WorkoutSession? getLastSessionForExercise(
    String exerciseName,
    String? splitId,
  ) {
    final sessions = getCompletedSessions(splitId: splitId);
    for (var session in sessions) {
      for (var exercise in session.exercises) {
        if (ExerciseCatalog.identity(exercise.name, exercise.exerciseId) ==
            ExerciseCatalog.identity(exerciseName)) {
          return session;
        }
      }
    }
    return null;
  }

  static Exercise? getLastExerciseData(String exerciseName, String? splitId) {
    final session = getLastSessionForExercise(exerciseName, splitId);
    if (session == null) return null;
    for (var exercise in session.exercises) {
      if (ExerciseCatalog.identity(exercise.name, exercise.exerciseId) ==
          ExerciseCatalog.identity(exerciseName)) {
        return exercise;
      }
    }
    return null;
  }

  static List<WorkoutSession> getSessionsForPlan(
    String planName,
    String? splitId,
  ) {
    return getSessions(
      splitId: splitId,
    ).where((s) => s.planName.toLowerCase() == planName.toLowerCase()).toList();
  }

  static List<int> getWeeksForPlan(String planName, String? splitId) {
    final sessions = getSessionsForPlan(planName, splitId);
    final weeks = sessions.map((s) => s.weekNumber).toSet().toList();
    weeks.sort();
    return weeks;
  }

  static WorkoutSession? getSessionForPlanAndWeek(
    String planName,
    int weekNumber,
    String? splitId,
  ) {
    final sessions = getSessionsForPlan(planName, splitId);
    for (var session in sessions) {
      if (session.weekNumber == weekNumber) {
        return session;
      }
    }
    return null;
  }

  static Set? getLastSetForExercise(String exerciseName, String? splitId) {
    final exercise = getLastExerciseData(exerciseName, splitId);
    if (exercise == null || exercise.sets.isEmpty) return null;
    return exercise.sets.last;
  }

  static double getExercisePR(String exerciseName, String? splitId) {
    final sessions = getCompletedSessions(splitId: splitId);
    double maxWeight = 0;
    for (var session in sessions) {
      for (var exercise in session.exercises) {
        if (ExerciseCatalog.identity(exercise.name, exercise.exerciseId) ==
            ExerciseCatalog.identity(exerciseName)) {
          for (var set in exercise.sets) {
            if (set.weight > maxWeight) {
              maxWeight = set.weight;
            }
          }
        }
      }
    }
    return maxWeight;
  }

  static List<String> getAllExerciseNames(String? splitId) {
    final names = <String, String>{};
    for (final session in getCompletedSessions(splitId: splitId)) {
      for (final e in session.exercises) {
        final id = ExerciseCatalog.identity(e.name, e.exerciseId);
        names.putIfAbsent(id, () => ExerciseCatalog.displayName(id, e.name));
      }
    }
    return names.values.toList()..sort();
  }

  /// Records keyed by stable exercise identity, including merged aliases.
  static Map<String, double> getAllExercisePRs(String? splitId) {
    final prs = <String, double>{};
    for (final session in getCompletedSessions(splitId: splitId)) {
      for (final e in session.exercises) {
        final id = ExerciseCatalog.identity(e.name, e.exerciseId);
        for (final set in e.sets.where((s) => s.reps > 0)) {
          if (set.weight > (prs[id] ?? 0)) prs[id] = set.weight;
        }
      }
    }
    return prs;
  }

  static List<Map<String, dynamic>> getExerciseProgression(
    String exerciseName,
    String? splitId,
  ) {
    final id = ExerciseCatalog.identity(exerciseName);
    final progression = <Map<String, dynamic>>[];
    for (final session in getCompletedSessions(splitId: splitId)) {
      final sets =
          session.exercises
              .where(
                (e) => ExerciseCatalog.identity(e.name, e.exerciseId) == id,
              )
              .expand((e) => e.sets)
              .where((s) => s.reps > 0)
              .toList();
      if (sets.isEmpty) continue;
      progression.add({
        'date': session.date,
        'maxWeight': sets.fold<double>(
          0,
          (max, s) => s.weight > max ? s.weight : max,
        ),
        'totalVolume': sets.fold<int>(
          0,
          (sum, s) => sum + (s.weight * s.reps).round(),
        ),
        'week': session.weekNumber,
      });
    }
    progression.sort(
      (a, b) => (a['date'] as DateTime).compareTo(b['date'] as DateTime),
    );
    return progression;
  }

  static int getWorkoutsThisWeek(
    String? splitId, {
    int firstDayOfWeek = DateTime.monday,
  }) {
    final weekStart = startOfWeek(DateTime.now(), firstDay: firstDayOfWeek);
    return getCompletedSessions(
      splitId: splitId,
    ).where((s) => !s.date.isBefore(weekStart)).length;
  }

  // ---------------------------------------------------------------------------
  // Bulk / week helpers — now id-based.
  // ---------------------------------------------------------------------------
  static Future<void> renameSessionWeek(
    String planName,
    int oldWeek,
    int newWeek,
    String? splitId,
  ) async {
    final matches =
        getSessionsForPlan(
          planName,
          splitId,
        ).where((s) => s.weekNumber == oldWeek).toList();
    for (final s in matches) {
      await upsertSession(
        s.copyWith(weekNumber: newWeek),
      ); // same id -> replace
    }
  }

  static Future<void> deleteSessionForPlanAndWeek(
    String planName,
    int weekNumber,
    String? splitId,
  ) async {
    final matches =
        _sessionsBox.values
            .where(
              (s) =>
                  s.deletedAt == null &&
                  s.planName.toLowerCase() == planName.toLowerCase() &&
                  (splitId == null || s.splitId == splitId) &&
                  s.weekNumber == weekNumber,
            )
            .toList();
    for (final s in matches) {
      await softDeleteSession(s.id!);
    }
  }

  static Future<void> clearAllPlans() async {
    await _plansBox.clear();
  }

  static Future<void> clearAllSessions() async {
    await _sessionsBox.clear();
  }

  static Future<void> clearSplitData() async {
    await _splitsBox.clear();
    await _splitPreferencesBox.clear();
  }

  /// Takes [rows] off the device without leaving tombstones or scheduling a
  /// sync. A row whose stored copy changed since [rows] were read stays. Only for account handover, where the rows belong to an account
  /// that no longer has the device.
  static Future<void> removeRowsRaw(
    TrainingBlockGraph rows, {
    Iterable<String> preferenceUserIds = const [],
    Map<String, RowStamp>? readAs,
  }) async {
    // Only rows still as they were read: a save that landed since (a
    // closing workout screen, which takes no lock, and may edit the very
    // object that was read) stays for the next preparation to deal with,
    // rather than vanishing unseen. [readAs] is what the caller read; without
    // it, the rows as they are now.
    bool unchanged(String kind, String id, RowStamp now, RowStamp current) =>
        now == (readAs?['$kind/$id'] ?? current);
    RowStamp stampOf(DateTime? updatedAt, bool? dirty, DateTime? deletedAt) => (
      updatedAt: updatedAt,
      dirty: dirty,
      deletedAt: deletedAt,
    );
    await ExerciseCatalog.removeRaw([
      for (final r in rows.exerciseDefinitions)
        if (ExerciseCatalog.getById(r.id) case final v?
            when unchanged(
              'exercise',
              r.id,
              stampOf(v.updatedAt, v.dirty, null),
              stampOf(r.updatedAt, r.dirty, null),
            ))
          r.id,
    ]);
    await _splitsBox.deleteAll([
      for (final r in rows.splits)
        if (_splitsBox.get(r.id) case final v?
            when unchanged(
              'split',
              r.id,
              stampOf(v.updatedAt, v.dirty, v.deletedAt),
              stampOf(r.updatedAt, r.dirty, r.deletedAt),
            ))
          r.id,
    ]);
    await _plansBox.deleteAll([
      for (final r in rows.plans)
        if (_plansBox.get(r.id) case final v?
            when unchanged(
              'plan',
              r.id!,
              stampOf(v.updatedAt, v.dirty, v.deletedAt),
              stampOf(r.updatedAt, r.dirty, r.deletedAt),
            ))
          r.id,
    ]);
    await _sessionsBox.deleteAll([
      for (final r in rows.sessions)
        if (_sessionsBox.get(r.id) case final v?
            when unchanged(
              'session',
              r.id!,
              stampOf(v.updatedAt, v.dirty, v.deletedAt),
              stampOf(r.updatedAt, r.dirty, r.deletedAt),
            ))
          r.id,
    ]);
    final blocks = Hive.box<TrainingBlock>(trainingBlocksBox);
    await blocks.deleteAll([
      for (final r in rows.blocks)
        if (blocks.get(r.id) case final v?
            when unchanged(
              'block',
              r.id,
              stampOf(v.updatedAt, v.dirty, v.deletedAt),
              stampOf(r.updatedAt, r.dirty, r.deletedAt),
            ))
          r.id,
    ]);
    final weeks = Hive.box<TrainingWeek>(trainingWeeksBox);
    await weeks.deleteAll([
      for (final r in rows.weeks)
        if (weeks.get(r.id) case final v?
            when unchanged(
              'week',
              r.id,
              stampOf(v.updatedAt, v.dirty, v.deletedAt),
              stampOf(r.updatedAt, r.dirty, r.deletedAt),
            ))
          r.id,
    ]);
    final progress = Hive.box<WorkoutProgress>(workoutProgressBox);
    await progress.deleteAll([
      for (final r in rows.progress)
        if (progress.get(r.id) case final v?
            when unchanged(
              'progress',
              r.id,
              stampOf(v.updatedAt, v.dirty, v.deletedAt),
              stampOf(r.updatedAt, r.dirty, r.deletedAt),
            ))
          r.id,
    ]);
    await _splitPreferencesBox.deleteAll(preferenceUserIds);
    await flushAllWorkoutData();
    // A delete is appended to the box file; compaction rewrites the file
    // without the removed rows.
    for (final box in <Box<dynamic>>[
      _splitsBox,
      _plansBox,
      _sessionsBox,
      Hive.box<TrainingBlock>(trainingBlocksBox),
      Hive.box<TrainingWeek>(trainingWeeksBox),
      Hive.box<WorkoutProgress>(workoutProgressBox),
      _splitPreferencesBox,
      if (Hive.isBoxOpen(ExerciseCatalog.boxName))
        Hive.box<dynamic>(ExerciseCatalog.boxName),
    ]) {
      await box.compact();
    }
  }

  static String? trainingCacheOwner() {
    final owners =
        [
          ...getAllSplitsRaw().map((r) => r.userId),
          ...getAllPlansRaw().map((r) => r.userId),
          ...getAllSessionsRaw().map((r) => r.userId),
          ...getAllTrainingBlocksRaw().map((r) => r.userId),
          ...getAllTrainingWeeksRaw().map((r) => r.userId),
          ...getAllWorkoutProgressRaw().map((r) => r.userId),
        ].whereType<String>().toSet();
    if (owners.length > 1) {
      throw StateError('This cache contains different owners.');
    }
    return owners.firstOrNull;
  }

  /// Clear All Data. Like a split clear and a restore, it first brings this
  /// device up to date with the server ([SyncService.syncBeforeReplacing]),
  /// so it also clears rows only the server has, and it throws
  /// [SyncRequiredException] without changing anything when it cannot.
  static Future<void> softDeleteAllWorkoutData() async {
    await SyncService.instance.syncBeforeReplacing();
    await SyncService.instance.runExclusiveLocalMutation(
      () => clearWorkoutGraphUnderGate(),
    );
  }

  static Future<void> softDeleteWorkoutDataForSplit(String splitId) async {
    await SyncService.instance.syncBeforeReplacing();
    await SyncService.instance.runExclusiveLocalMutation(
      () => clearWorkoutGraphUnderGate(splitId: splitId),
    );
  }

  static Future<void> clearWorkoutGraphUnderGate({String? splitId}) async {
    final owner = trainingCacheOwner();
    await recoverTrainingOperations(ownerId: owner);
    final graph = TrainingBlockMigration.prepareGraph(
      readTrainingGraph(ownerId: owner).ownedBy(owner),
      rescue: TrainingBlockMigration.rescueAvailableFor(owner),
    );
    final cleared = graph.clearWorkouts(splitId: splitId);
    await TrainingBlockRestore().replaceUnderGate(
      graph: cleared,
      stampRecords: false,
    );
  }

  static Future<void> replaceAllWorkoutData({
    required String? userId,
    required List<Split> splits,
    required String activeSplitId,
    required List<WorkoutPlan> plans,
    required List<WorkoutSession> sessions,
    List<ExerciseDefinition> exerciseDefinitions = const [],
    List<TrainingBlock> blocks = const [],
    List<TrainingWeek> weeks = const [],
    List<WorkoutProgress> progress = const [],
    String? operationId,
    Map<String, dynamic> settings = const {},
  }) async {
    // A restore compares the backup with what this device holds, so it first
    // takes in the server's rows: the ones only the server has are then
    // replaced too, and rows another device deleted are restored under new
    // identities instead of being deleted again by the next pull.
    await SyncService.instance.syncBeforeReplacing();
    await TrainingBlockRestore().replace(
      graph: TrainingBlockGraph(
        ownerId: userId,
        exerciseDefinitions: exerciseDefinitions,
        activeSplitId: activeSplitId,
        splits: splits,
        plans: plans,
        sessions: sessions,
        blocks: blocks,
        weeks: weeks,
        progress: progress,
      ),
      settings: settings,
      operationId: operationId,
    );
  }
}
