import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/exercise_definition.dart';
import 'exercise_catalog.dart';
import '../models/split.dart';
import '../models/split_preference.dart';
import '../models/training_block.dart';
import '../models/training_week.dart';
import '../models/workout_plan.dart';
import '../models/workout_progress.dart';
import '../models/workout_session.dart';
import '../utils/training_block_identity.dart';
import 'hive_service.dart';
import 'supabase_service.dart';
import 'sync_clock.dart';
import 'training_block_lifecycle.dart';
import 'training_block_migration.dart';
import 'training_block_restore.dart';
import 'workout_progression_service.dart';

/// Why deleting a training block was refused.
enum TrainingBlockDeletionReason {
  /// A split keeps at least one block.
  lastBlock,

  /// A workout or a plan's position is in the block, here or on another device.
  inUse,

  /// The block's split was deleted elsewhere.
  splitDeleted,

  /// This account has not reached the training schema that can delete blocks,
  /// or the server asks for a newer app.
  updateRequired,

  /// The block is not available in this account.
  unavailable,
}

class TrainingBlockDeletionException implements Exception {
  final TrainingBlockDeletionReason reason;

  /// The local reason, when this device found the block in use itself.
  final BlockDeletionBlocker? blocker;
  const TrainingBlockDeletionException(this.reason, {this.blocker});

  @override
  String toString() => 'TrainingBlockDeletionException($reason)';
}

enum SyncStatus {
  savedOnDevice,
  pending,
  synced,
  upgradeRequired,
  retryableError,

  /// The last sync finished, but set aside at least one change the server
  /// rejected or this device could not apply. It stays on this device and is
  /// tried again on every sync.
  notAllSynced,
}

/// One row that could not be uploaded or applied. The sync sets it aside,
/// keeps it on this device (still pending when it is a local change), and
/// carries on with the rest.
class SyncRowRejected extends StateError {
  SyncRowRejected(super.message);
}

/// An action that changes data on every device (restoring a backup, clearing
/// a split) needs this device to be up to date with the server first, and it
/// could not be.
class SyncRequiredException implements Exception {
  /// The server asks for a newer app before this account can sync.
  final bool updateRequired;
  const SyncRequiredException({this.updateRequired = false});

  String get message =>
      updateRequired
          ? 'Update OpenGym first, so this reaches your other devices too.'
          : "Couldn't reach the server. Connect to the internet and try "
              'again, so this reaches your other devices too.';

  @override
  String toString() => 'SyncRequiredException($message)';
}

class _SyncAccount {
  final String id;
  final int generation;
  _SyncAccount(this.id) : generation = SupabaseService.accountGeneration;
  bool get current =>
      SupabaseService.currentUserId == id &&
      SupabaseService.accountGeneration == generation;
  void check() {
    if (!current) throw StateError('The sync account changed.');
  }
}

/// Whole-row LWW sync over the existing Hive graph. Table pulls use bounded
/// pages; full reconciliation repairs commits whose timestamps precede a cursor.
class SyncService {
  SyncService._();
  static final SyncService instance = SyncService._();
  static const _pageSize = 500;
  static const _tables = [
    'exercise_definitions',
    'splits',
    'training_blocks',
    'training_weeks',
    'workout_plans',
    'workout_sessions',
    'workout_progress',
    'split_preferences',
  ];
  Future<bool>? _activeSync;
  Future<void>? _exclusiveMutation;
  Timer? _debounce;
  final StreamController<void> _changes = StreamController<void>.broadcast();
  final StreamController<void> _statusChanges =
      StreamController<void>.broadcast();
  String? _lastSuccessfulUserId;
  String? _lastFailedUserId;
  String? _upgradeRequiredUserId;

  /// Rows set aside by the last sync of [_rejectedUserId], by `table/id`, with
  /// the reason. Cleared when the next sync starts, which tries them again.
  final Map<String, String> _rejected = {};
  String? _rejectedUserId;

  /// Whether the server judges each edit on its own clock
  /// (`20261203130000_server_clock_conflicts.sql`): a row's edit time is then
  /// the earlier of its stamp and when the server stored it, and this device
  /// decides conflicts the same way. Measured at the start of every sync.
  bool _serverJudgesEditTimes = false;

  /// The rows the last sync set aside, by `table/id`, with the reason.
  @visibleForTesting
  Map<String, String> get rejectedRows => Map.unmodifiable(_rejected);

  /// The training schema each account last negotiated with the server: 4 once
  /// the migration is live, 3 against an older server. Absent until known.
  final Map<String, int> _schemaByUser = {};
  static const String _schemaHeader = 'x-opengym-training-schema';
  static String _schemaKey(String user) => 'training_schema_$user';
  Stream<void> get changes => _changes.stream;
  Stream<void> get statusChanges => _statusChanges.stream;
  SupabaseClient get _db => SupabaseService.client;
  bool get _canSync =>
      SupabaseService.isConfigured && SupabaseService.currentUserId != null;

  SyncStatus get status {
    final user = SupabaseService.currentUserId;
    if (user == null) return SyncStatus.savedOnDevice;
    if (_upgradeRequiredUserId == user) return SyncStatus.upgradeRequired;
    if (_lastFailedUserId == user) return SyncStatus.retryableError;
    if (_rejectedUserId == user && _rejected.isNotEmpty) {
      return SyncStatus.notAllSynced;
    }
    if (ExerciseCatalog.stored.any((d) => d.dirty) ||
        HiveService.getDirtySplits(deleted: false).isNotEmpty ||
        HiveService.getDirtySplits(deleted: true).isNotEmpty ||
        HiveService.getDirtySplitPreferences().isNotEmpty ||
        HiveService.getDirtyPlans().isNotEmpty ||
        HiveService.getDirtySessions().isNotEmpty ||
        HiveService.getAllTrainingBlocksRaw().any((r) => r.dirty == true) ||
        HiveService.getAllTrainingWeeksRaw().any((r) => r.dirty == true) ||
        HiveService.getAllWorkoutProgressRaw().any((r) => r.dirty == true)) {
      return SyncStatus.pending;
    }
    if (_activeSync != null || _lastSuccessfulUserId != user) {
      return SyncStatus.savedOnDevice;
    }
    return SyncStatus.synced;
  }

  int _schemaFor(String? user) => user == null ? 3 : _schemaByUser[user] ?? 3;

  /// Block deletion and shortening are offered only once the server has
  /// accepted training schema 4 for [owner]. Local-only data (no owner) has no
  /// server to disagree with. [changes] fires when a sync cycle finishes, which
  /// is when this can flip from false to true.
  bool blockLifecycleAvailable(String? owner) =>
      owner == null || _schemaFor(owner) >= 4;

  /// The duration clock to stamp on a block whose planned length [owner] is
  /// changing at [at]: [at] where the clock means something (local-only data,
  /// or an account whose server resolves block length on it), otherwise null.
  /// Every writer of `plannedWeekCount` stamps through this, so a signed-in
  /// account below schema 4 never carries a clock that could later beat a
  /// clock-less write made by an older app in the meantime.
  DateTime? durationClockFor(String? owner, DateTime at) => stampDurationClock(
    at,
    owner: owner,
    lifecycleAvailable: blockLifecycleAvailable,
  );

  /// Local blocks of [user] must carry no duration clock while the account is
  /// below schema 4. One may have been stamped while the account was known to
  /// be at 4 (a server rolled back since), or while the data was still
  /// local-only (adoption keeps those; they are meaningful once the account
  /// negotiates 4 and are dropped here when it does not).
  Future<void> _dropDurationClocks(String user, _SyncAccount account) async {
    for (final block in HiveService.getAllTrainingBlocksRaw().where(
      (b) => b.userId == user && b.plannedWeekCountUpdatedAt != null,
    )) {
      account.check();
      await HiveService.putTrainingBlockRaw(
        block.copyWith(plannedWeekCountUpdatedAt: null),
      );
    }
  }

  /// Pretends [user] negotiated [level] without a server.
  @visibleForTesting
  void setNegotiatedSchema(String user, int level) =>
      _schemaByUser[user] = level;

  @visibleForTesting
  void forgetNegotiatedSchemas() {
    _schemaByUser.clear();
    _upgradeRequiredUserId = null;
    _serverJudgesEditTimes = false;
    _rejected.clear();
    _rejectedUserId = null;
  }

  /// Loads the levels remembered from earlier runs so the answer is right
  /// before the first sync of a session, and the clock offset measured last,
  /// so edits made before that sync are stamped on the server's clock.
  Future<void> restoreNegotiatedSchemas() async {
    await SyncClock.restore();
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys()) {
      if (!key.startsWith('training_schema_')) continue;
      final level = prefs.getInt(key);
      if (level != null) {
        _schemaByUser.putIfAbsent(
          key.substring('training_schema_'.length),
          () => level,
        );
      }
    }
  }

  /// Asks for schema 4, then 3. Against a server without the block lifecycle
  /// migration activation refuses header 4 with PT426 and header 3 works. If 3
  /// is refused too the account needs a newer app than this one, so the first
  /// PT426 is rethrown and the update-required state is kept.
  Future<int> _negotiateSchema(_SyncAccount account) async {
    try {
      return await _activateSchema(account, 4);
    } on PostgrestException catch (first) {
      if (first.code != 'PT426') rethrow;
      try {
        return await _activateSchema(account, 3);
      } on PostgrestException catch (second) {
        if (second.code == 'PT426') throw first;
        rethrow;
      }
    }
  }

  /// Sends [level] as the training schema on every request [client] makes
  /// from now on: the activation that follows, and each push and pull after
  /// it, which the server's guard refuses below the account's level.
  ///
  /// The level is set on the client, not on `client.rest`. The SDK copies the
  /// client's own headers over the REST client's on every `rpc()` and
  /// `from()`, so a level written to `rest.headers` is replaced by the one
  /// the client was created with (3) before the request leaves the device:
  /// asking for 4 then sends 3, the server answers 3, and the activation is
  /// never acknowledged.
  @visibleForTesting
  static void applySchemaHeader(SupabaseClient client, int level) {
    client.headers = {...client.headers, _schemaHeader: '$level'};
  }

  Future<int> _activateSchema(_SyncAccount account, int level) async {
    applySchemaHeader(_db, level);
    final capability = await _checked(
      _db.rpc('activate_training_schema'),
      account,
    );
    if (capability is! int || capability != level) {
      throw StateError('The training schema was not acknowledged.');
    }
    return level;
  }

  /// How long the delete procedure may take before the call is abandoned. The
  /// mutation gate is held for the whole call, so it must not wait for the
  /// operating system's socket timeout. A response lost after the server
  /// committed is repaired by the next pull, which brings the tombstones.
  @visibleForTesting
  static Duration blockDeleteTimeout = const Duration(seconds: 15);

  /// Deletes an unused training block through the server's guarded procedure,
  /// which re-checks everything under the account lock, and mirrors the result
  /// locally. Throws [TrainingBlockDeletionException] for a refusal, in which
  /// case no local data changed.
  ///
  /// The sync runs before the mutation gate is taken and never inside it:
  /// [syncNow] waits for the gate, so calling it from inside would deadlock.
  Future<void> deleteTrainingBlock({
    required String splitId,
    required String blockId,
  }) async {
    final user = SupabaseService.currentUserId;
    if (!_canSync || user == null) {
      throw StateError('Sign in to delete a training block here.');
    }
    // Let this device's pending work reach the server first, so the server's
    // in-use check sees it. Errors are retried by the next trigger.
    await syncNow();
    final account = _SyncAccount(user);
    await runExclusiveLocalMutation(() async {
      if (_schemaFor(user) < 4) {
        throw const TrainingBlockDeletionException(
          TrainingBlockDeletionReason.updateRequired,
        );
      }
      await TrainingBlockRestore().recover(ownerId: user);
      await HiveService.recoverTrainingOperations(ownerId: user);
      await WorkoutProgressionService(ownerId: () => user).replayUnderGate();
      final block = HiveService.getTrainingBlockById(blockId);
      if (block == null ||
          block.splitId != splitId ||
          block.userId != user ||
          block.deletedAt != null) {
        throw const TrainingBlockDeletionException(
          TrainingBlockDeletionReason.unavailable,
        );
      }
      final split = HiveService.getSplitById(splitId);
      if (split == null || split.userId != user || split.deletedAt != null) {
        throw const TrainingBlockDeletionException(
          TrainingBlockDeletionReason.splitDeleted,
        );
      }
      final blocker = blockDeletionBlocker(
        block,
        blocks: HiveService.getAllTrainingBlocksRaw().where(
          (b) => b.userId == user,
        ),
        weeks: HiveService.getAllTrainingWeeksRaw().where(
          (w) => w.userId == user,
        ),
        progress: HiveService.getAllWorkoutProgressRaw().where(
          (p) => p.userId == user,
        ),
        sessions: HiveService.getAllSessionsRaw().where(
          (s) => s.userId == user,
        ),
      );
      if (blocker != null) {
        throw TrainingBlockDeletionException(switch (blocker) {
          BlockDeletionBlocker.lastBlock =>
            TrainingBlockDeletionReason.lastBlock,
          _ => TrainingBlockDeletionReason.inUse,
        }, blocker: blocker);
      }
      dynamic result;
      try {
        result = await _checked(
          _db
              .rpc('delete_training_block', params: {'target': blockId})
              .timeout(blockDeleteTimeout),
          account,
        );
      } on TimeoutException {
        // The server may have committed with the response lost; a prompt sync
        // pulls the tombstones if it did. The debounce is only armed here: the
        // mutation gate is still held and is released as this throws.
        scheduleSync();
        rethrow;
      } on PostgrestException catch (error) {
        if (error.code == 'PT426') {
          _upgradeRequiredUserId = user;
          _statusChanges.add(null);
          throw const TrainingBlockDeletionException(
            TrainingBlockDeletionReason.updateRequired,
          );
        }
        if (error.code == 'PT409') {
          throw TrainingBlockDeletionException(switch (error.details) {
            'last_block' => TrainingBlockDeletionReason.lastBlock,
            'split_deleted' => TrainingBlockDeletionReason.splitDeleted,
            _ => TrainingBlockDeletionReason.inUse,
          });
        }
        rethrow;
      }
      if (result is! Map || result['block'] is! Map) {
        // Null means the server has no such block. That does not mean no
        // device has it (an unsynced device can hold a block under a
        // deterministic id), so nothing is deleted here: the sync above
        // uploads every block this device holds, and a miss is retried.
        throw StateError('The server does not have this block yet. Try again.');
      }
      final remoteWeeks =
          (result['weeks'] as List? ?? const [])
              .map((w) => Map<String, dynamic>.from(w as Map))
              .toList();
      await _applyRow(
        'training_blocks',
        Map<String, dynamic>.from(result['block'] as Map),
        user,
      );
      for (final week in remoteWeeks) {
        await _applyRow('training_weeks', week, user);
      }
      // Weeks the server never saw (allocated here, not yet uploaded) are
      // part of the deleted block too.
      final stored = HiveService.getTrainingBlockById(blockId);
      await tombstoneTrainingBlockLocally(
        blockId,
        at: stored?.deletedAt,
        onlyLiveWeeks: true,
      );
      await HiveService.flushTrainingData();
    });
    _changes.add(null);
    _statusChanges.add(null);
    if (HiveService.getTrainingBlockById(blockId)?.dirty == true) {
      scheduleSync();
    }
  }

  /// Marks a block and its live weeks deleted on this device and queues the
  /// tombstones for upload. The caller owns the mutation gate. With
  /// [onlyLiveWeeks] the block itself is left as it is.
  static Future<void> tombstoneTrainingBlockLocally(
    String blockId, {
    DateTime? at,
    bool onlyLiveWeeks = false,
  }) async {
    final now = at ?? SyncClock.now();
    final block = HiveService.getTrainingBlockById(blockId);
    if (block == null) return;
    if (!onlyLiveWeeks && block.deletedAt == null) {
      await HiveService.putTrainingBlockRaw(
        block.copyWith(deletedAt: now, updatedAt: now, dirty: true),
      );
    }
    for (final week in HiveService.getAllTrainingWeeksRaw().where(
      (w) => w.blockId == blockId && w.deletedAt == null,
    )) {
      await HiveService.putTrainingWeekRaw(
        week.copyWith(deletedAt: now, updatedAt: now, dirty: true),
      );
    }
  }

  void notifyLocalChange() {
    _changes.add(null);
    _statusChanges.add(null);
    scheduleSync();
  }

  void scheduleSync() {
    if (!_canSync) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 2), syncNow);
    _statusChanges.add(null);
  }

  Future<T> runExclusiveLocalMutation<T>(Future<T> Function() mutation) async {
    while (true) {
      final pending = _exclusiveMutation ?? _activeSync;
      if (pending == null) break;
      await pending;
    }
    _debounce?.cancel();
    _debounce = null;
    final completer = Completer<void>();
    _exclusiveMutation = completer.future;
    try {
      return await mutation();
    } finally {
      _exclusiveMutation = null;
      completer.complete();
    }
  }

  Future<void> syncNow({bool fullReconciliation = false}) =>
      _sync(fullReconciliation);

  /// Runs a sync, or joins the one running, and says whether it finished.
  /// A sync that set rows aside still finished.
  Future<bool> _sync(bool fullReconciliation) async {
    if (!_canSync) return false;
    final mutation = _exclusiveMutation;
    if (mutation != null) await mutation;
    final active = _activeSync;
    if (active != null) {
      final finished = await active;
      if (fullReconciliation) return _sync(true);
      return finished;
    }
    final sync = _runSyncCycle(fullReconciliation);
    _activeSync = sync;
    _statusChanges.add(null);
    return sync;
  }

  /// Brings this device up to date with the server before an action that
  /// replaces data on every device: restoring a backup or clearing a split.
  /// Those read what this device holds, so a row only the server has would
  /// otherwise come back on the next pull, and a row another device deleted
  /// would be restored under an identity the server keeps deleted. Throws
  /// [SyncRequiredException] when it cannot, so the action changes nothing.
  /// Does nothing without an account to sync. Call it before taking the
  /// mutation gate: the sync waits for that gate.
  Future<void> syncBeforeReplacing() async {
    if (!_canSync) return;
    final user = SupabaseService.currentUserId;
    final finished = await _sync(true);
    if (!finished || SupabaseService.currentUserId != user) {
      throw SyncRequiredException(
        updateRequired: user != null && _upgradeRequiredUserId == user,
      );
    }
  }

  Future<T> _checked<T>(Future<T> future, _SyncAccount account) async {
    final result = await future;
    account.check();
    return result;
  }

  Future<bool> _runSyncCycle(bool requestedFull) async {
    final user = SupabaseService.currentUserId;
    if (user == null) return false;
    final account = _SyncAccount(user);
    _rejected.clear();
    _rejectedUserId = user;
    try {
      await _checked(TrainingBlockRestore().recover(ownerId: user), account);
      await _checked(
        HiveService.recoverTrainingWeekRebase(ownerId: user),
        account,
      );
      // Activation/backfill is serialized on the server, and runs before any
      // migrated upload. Missing schema or an incompatible API fails closed.
      final schema = await _negotiateSchema(account);
      final previous = _schemaByUser[user] ?? 0;
      _schemaByUser[user] = schema;
      final prefs = await _checked(SharedPreferences.getInstance(), account);
      // The last level negotiated, not the highest: a server which can no
      // longer offer 4 must not leave this device offering shortening after a
      // restart.
      if (schema != prefs.getInt(_schemaKey(user))) {
        await _checked(prefs.setInt(_schemaKey(user), schema), account);
      }
      if (schema < 4) {
        await _checked(_dropDurationClocks(user, account), account);
      }
      if (schema != previous) _changes.add(null);
      await _measureServerClock(account);
      final lastFull = DateTime.tryParse(
        prefs.getString('training_full_pull_$user') ?? '',
      );
      final full =
          requestedFull ||
          lastFull == null ||
          DateTime.now().difference(lastFull) >= const Duration(hours: 24);
      for (final table in _tables) {
        await _pull(
          table,
          account,
          full:
              full ||
              table == 'exercise_definitions' ||
              table == 'splits' ||
              table == 'training_blocks' ||
              table == 'training_weeks',
        );
      }
      await _checked(HiveService.ensureSplitWorkspace(user), account);
      await _checked(
        TrainingBlockMigration().normalizeUnderGate(ownerId: user),
        account,
      );
      // Each row is uploaded on its own terms: one the server rejects, or
      // that fails validation here, is set aside and the rest still go.
      for (final d in ExerciseCatalog.stored.where((d) => d.dirty)) {
        await _unlessRejected(
          'exercise_definitions',
          d.id,
          () => _push('exercise_definitions', _exerciseRow(d), account),
        );
      }
      for (final split in HiveService.getDirtySplits(deleted: false)) {
        await _unlessRejected(
          'splits',
          split.id,
          () => _pushSplit(split, account),
        );
      }
      for (final block in HiveService.getAllTrainingBlocksRaw().where(
        (r) => r.dirty == true,
      )) {
        await _unlessRejected(
          'training_blocks',
          block.id,
          () => _push('training_blocks', _blockRow(block), account),
        );
      }
      for (final week in HiveService.getAllTrainingWeeksRaw().where(
        (r) => r.dirty == true,
      )) {
        await _unlessRejected(
          'training_weeks',
          week.id,
          () => _pushWeek(week, account),
        );
      }
      for (final plan in HiveService.getDirtyPlans()) {
        await _unlessRejected(
          'workout_plans',
          '${plan.id}',
          () => _push('workout_plans', _planRow(plan), account),
        );
      }
      for (final session in HiveService.getDirtySessions()) {
        await _unlessRejected(
          'workout_sessions',
          '${session.id}',
          () => _push('workout_sessions', _sessionRow(session), account),
        );
      }
      for (final progress in HiveService.getAllWorkoutProgressRaw().where(
        (r) => r.dirty == true,
      )) {
        await _unlessRejected(
          'workout_progress',
          progress.id,
          () => _push('workout_progress', _progressRow(progress), account),
        );
      }
      for (final preference in HiveService.getDirtySplitPreferences()) {
        await _unlessRejected(
          'split_preferences',
          preference.userId,
          () => _push('split_preferences', _preferenceRow(preference), account),
        );
      }
      for (final split in HiveService.getDirtySplits(deleted: true)) {
        await _unlessRejected(
          'splits',
          split.id,
          () => _push('splits', _splitRow(split), account),
        );
      }
      for (final table in _tables) {
        await _pull(table, account, full: false);
      }
      // The final pull can deliver a new completion or parent tombstone too.
      // Normalize/replay only after all progress rows have reconciled, before
      // the single provider refresh published by this cycle.
      await _checked(
        TrainingBlockMigration().normalizeUnderGate(ownerId: user),
        account,
      );
      if (full) {
        await _checked(
          prefs.setString(
            'training_full_pull_$user',
            DateTime.now().toUtc().toIso8601String(),
          ),
          account,
        );
      }
      _lastSuccessfulUserId = user;
      _lastFailedUserId = null;
      _upgradeRequiredUserId = null;
      if (_rejected.isNotEmpty) {
        debugPrint('Sync set aside ${_rejected.length} rows: $_rejected');
      }
      return true;
    } catch (error) {
      if (account.current) {
        _lastFailedUserId = user;
        if (error is PostgrestException && error.code == 'PT426') {
          _upgradeRequiredUserId = user;
        }
        debugPrint('Sync deferred: $error');
      }
      return false;
    } finally {
      _activeSync = null;
      if (account.current) {
        _changes.add(null);
        _statusChanges.add(null);
      }
    }
  }

  static String _cursorKey(String table) => switch (table) {
    'workout_plans' => 'plans_last_pulled',
    'workout_sessions' => 'sessions_last_pulled',
    _ => '${table}_last_pulled',
  };

  Future<void> _pull(
    String table,
    _SyncAccount account, {
    required bool full,
  }) async {
    final prefs = await _checked(SharedPreferences.getInstance(), account);
    final cursor = prefs.getString(_cursorKey(table));
    String? maxSeq = cursor;
    // The earliest row set aside: the cursor must not pass it, so the next
    // pull reads it again.
    String? held;
    String? afterId;
    String? afterSequence;
    final idColumn = table == 'split_preferences' ? 'user_id' : 'id';
    while (true) {
      var query = _db.from(table).select().eq('user_id', account.id);
      if (full) {
        if (afterId != null) query = query.gt(idColumn, afterId);
      } else {
        if (cursor != null) query = query.gte('server_seq', cursor);
        if (afterId != null) {
          query = query.or(
            'server_seq.gt.$afterSequence,and(server_seq.eq.$afterSequence,$idColumn.gt.$afterId)',
          );
        }
      }
      final request =
          full
              ? query.order(idColumn, ascending: true).limit(_pageSize)
              : query
                  .order('server_seq', ascending: true)
                  .order(idColumn, ascending: true)
                  .limit(_pageSize);
      final rows = await _checked(request, account);
      for (final row in rows) {
        account.check();
        final applied = await _unlessRejected(
          table,
          '${row[idColumn]}',
          () => _checked(_applyRow(table, row, account.id), account),
        );
        if (applied) {
          maxSeq = _maxSequence(maxSeq, row['server_seq']);
        } else if (row['server_seq'] != null) {
          final seq = row['server_seq'].toString();
          held = held == null || _maxSequence(held, seq) == held ? seq : held;
        }
      }
      if (rows.length < _pageSize) break;
      afterId = rows.last[idColumn] as String;
      afterSequence = rows.last['server_seq'] as String;
    }
    // No cursor passes a row that failed graph validation or local persistence.
    final next = held ?? maxSeq;
    if (next != null) {
      await _checked(prefs.setString(_cursorKey(table), next), account);
    }
  }

  /// Runs [step] for one row. When the row is rejected (validation here, a
  /// server error that concerns that row only, or a row this app cannot read)
  /// it is recorded and set aside, and false is returned so the sync carries
  /// on. Anything else (the network, the account, an update being required)
  /// still stops the whole sync.
  Future<bool> _unlessRejected(
    String table,
    String id,
    Future<void> Function() step,
  ) async {
    try {
      await step();
      return true;
    } on SyncRowRejected catch (error) {
      _rejected['$table/$id'] = error.message;
    } on FormatException catch (error) {
      _rejected['$table/$id'] = error.message;
    } on PostgrestException catch (error) {
      if (!rejectsOnlyThisRow(error)) rethrow;
      _rejected['$table/$id'] = '${error.code}: ${error.message}';
    }
    return false;
  }

  /// The parent of [row] that this sync set aside, if any.
  String? _setAsideParent(Map<String, dynamic> row) {
    for (final (table, column) in const [
      ('splits', 'split_id'),
      ('training_blocks', 'block_id'),
      ('workout_plans', 'plan_id'),
      ('training_weeks', 'training_week_id'),
      ('training_weeks', 'active_week_id'),
    ]) {
      final key = '$table/${row[column]}';
      if (row[column] != null && _rejected.containsKey(key)) return key;
    }
    return null;
  }

  /// A refusal about the row itself: invalid data (SQLSTATE class 22), a
  /// broken constraint or link (class 23, which the triggers raise for an
  /// unavailable parent), a raised exception, or an ownership check.
  @visibleForTesting
  static bool rejectsOnlyThisRow(PostgrestException error) {
    final code = error.code ?? '';
    return code.startsWith('22') ||
        code.startsWith('23') ||
        code == 'P0001' ||
        code == '42501';
  }

  /// Asks the server for its clock and corrects [SyncClock] by it. A server
  /// without `public.sync_clock()` (before 20261203130000) judges conflicts
  /// by the raw stamps, and this device then does too.
  Future<void> _measureServerClock(_SyncAccount account) async {
    final sentAt = SyncClock.deviceNow();
    Object? value;
    try {
      value = await _checked(
        _db.rpc<dynamic>('sync_clock', params: const {}, get: true),
        account,
      );
    } on PostgrestException catch (error) {
      if (error.code == 'PT426') rethrow;
      _serverJudgesEditTimes = false;
      return;
    }
    final receivedAt = SyncClock.deviceNow();
    final server = value is String ? DateTime.tryParse(value) : null;
    _serverJudgesEditTimes = server != null;
    if (server == null) return;
    await _checked(
      SyncClock.observe(server: server, sentAt: sentAt, receivedAt: receivedAt),
      account,
    );
  }

  /// When the edit in [row] was made, as the server judges it: the stamp its
  /// writer sent, but never later than when the server stored the row. A
  /// phone whose clock runs fast cannot make an edit look newer than it is.
  ///
  /// [local] is the stamp this device holds for the same row. When the two
  /// are the same instant they are the same edit, so the stamp is kept as it
  /// is: a stamp a little ahead of the server's clock must not make this
  /// device's own copy look newer than the server's copy of the same edit.
  DateTime? _editTime(
    Map<String, dynamic> row, {
    String column = 'updated_at',
    DateTime? local,
  }) {
    final stamp = _parseTs(row[column]);
    if (!_serverJudgesEditTimes || stamp == null) return stamp;
    if (local != null && local.isAtSameMomentAs(stamp)) return stamp;
    final value = row['server_seq'];
    final stored = value is String ? DateTime.tryParse(value)?.toUtc() : null;
    return stored != null && stored.isBefore(stamp) ? stored : stamp;
  }

  /// Whether this device holds a change to the row that is not uploaded yet.
  bool _pendingLocally(String table, String id) => switch (table) {
    'exercise_definitions' =>
      ExerciseCatalog.stored.where((d) => d.id == id).firstOrNull?.dirty ==
          true,
    'splits' => HiveService.getSplitById(id)?.dirty == true,
    'training_blocks' => HiveService.getTrainingBlockById(id)?.dirty == true,
    'training_weeks' => HiveService.getTrainingWeekById(id)?.dirty == true,
    'workout_plans' => HiveService.getPlanById(id)?.dirty == true,
    'workout_sessions' => HiveService.getSessionById(id)?.dirty == true,
    'workout_progress' => HiveService.getWorkoutProgressById(id)?.dirty == true,
    'split_preferences' => HiveService.getSplitPreference(id)?.dirty == true,
    _ => throw StateError('Unknown sync table.'),
  };

  bool _isBootstrap(String table, String id) {
    if (table == 'training_blocks') {
      final b = HiveService.getTrainingBlockById(id);
      return b != null &&
          b.updatedAt == null &&
          b.id == legacyTrainingBlockId(b.splitId);
    }
    if (table == 'training_weeks') {
      final w = HiveService.getTrainingWeekById(id);
      return w != null &&
          w.updatedAt == null &&
          w.id == legacyTrainingWeekId(w.splitId, w.number);
    }
    if (table == 'workout_progress') {
      final p = HiveService.getWorkoutProgressById(id);
      return p != null &&
          p.updatedAt == null &&
          p.revision == initialProgressRevision(p.splitId, p.planId);
    }
    return false;
  }

  Future<void> _push(
    String table,
    Map<String, dynamic> row,
    _SyncAccount account,
  ) async {
    account.check();
    if (row['user_id'] != account.id) {
      throw SyncRowRejected('A pending row belongs to a different account.');
    }
    final parent = _setAsideParent(row);
    if (parent != null) {
      // The server would refuse it too, so it waits without a request.
      throw SyncRowRejected('Waits for $parent, which was set aside.');
    }
    _validateRow(table, row, account.id);
    final id = (row['id'] ?? row['user_id']) as String;
    final bootstrap = _isBootstrap(table, id) && row['deleted_at'] == null;
    var rows = await _checked(
      _db.from(table).upsert(row, ignoreDuplicates: bootstrap).select(),
      account,
    );
    if (bootstrap && rows.isEmpty) {
      rows = await _checked(
        _db
            .from(table)
            .select()
            .eq('user_id', account.id)
            .eq('id', id)
            .limit(1),
        account,
      );
    }
    if (rows.length != 1) {
      throw SyncRowRejected('The server did not acknowledge this write.');
    }
    final acknowledged = rows.single;
    final latest = _localRow(table, id);
    if (latest == null || !_same(latest, row)) return;
    if (!_rowMatches(row, acknowledged)) {
      // The server's answer to this very row is the outcome of the conflict,
      // whatever the stamps say: the stored row won, or the server completed
      // the row (links, kept fields, a merged duration).
      await _checked(
        _applyRow(table, acknowledged, account.id, acknowledged: true),
        account,
      );
      return;
    }
    await _checked(_markClean(table, id), account);
  }

  Future<void> _pushSplit(Split split, _SyncAccount account) async {
    for (var attempt = 0; attempt <= 5; attempt++) {
      try {
        await _push('splits', _splitRow(split), account);
        return;
      } on PostgrestException catch (error) {
        final capacity =
            error.code == '23514' &&
            error.message.contains('at most 5 active splits');
        if ((capacity || error.code == '23505') &&
            await _releaseDeletedSplit(
              account,
              name: capacity ? null : split.name,
            )) {
          continue;
        }
        if (error.code != '23505') rethrow;
        final rows = await _checked(
          _db
              .from('splits')
              .select('name')
              .eq('user_id', account.id)
              .isFilter('deleted_at', null),
          account,
        );
        final names =
            rows.map((r) => (r['name'] as String).toLowerCase()).toSet();
        var index = 2;
        String candidate;
        do {
          final suffix = ' ($index)';
          candidate =
              '${split.name.substring(0, split.name.length.clamp(0, 24 - suffix.length))}$suffix';
          index++;
        } while (names.contains(candidate.toLowerCase()));
        final renamed = split.copyWith(
          name: candidate,
          updatedAt: SyncClock.now(),
          dirty: true,
        );
        await _checked(HiveService.putSplitRaw(renamed), account);
        await _push('splits', _splitRow(renamed), account);
        return;
      }
    }
    throw SyncRowRejected('Split replacement could not free capacity.');
  }

  /// Restores may replace all five profile identities. Release one pending
  /// tombstone only after the server rejects capacity/name reuse; ordinary
  /// cycles retain parents-first / deleted-splits-last ordering.
  Future<bool> _releaseDeletedSplit(
    _SyncAccount account, {
    String? name,
  }) async {
    final deleted =
        HiveService.getDirtySplits(deleted: true)
            .where(
              (s) => name == null || s.name.toLowerCase() == name.toLowerCase(),
            )
            .toList();
    if (deleted.isEmpty) return false;
    final remote = await _checked(
      _db
          .from('splits')
          .select()
          .eq('user_id', account.id)
          .isFilter('deleted_at', null),
      account,
    );
    final prefs = await _checked(
      _db.from('split_preferences').select().eq('user_id', account.id),
      account,
    );
    final active = prefs.firstOrNull?['active_split_id'];
    final candidates =
        deleted.where((s) => remote.any((r) => r['id'] == s.id)).toList()..sort(
          (a, b) => (a.id == active ? 1 : 0).compareTo(b.id == active ? 1 : 0),
        );
    if (candidates.isEmpty) return false;
    final target = candidates.first;
    if (target.id == active) {
      final alternate =
          remote
              .where(
                (r) =>
                    r['id'] != active &&
                    HiveService.getSplitById(r['id'] as String)?.deletedAt ==
                        null &&
                    HiveService.getSplitById(r['id'] as String) != null,
              )
              .firstOrNull;
      final preference = HiveService.getSplitPreference(account.id);
      if (alternate == null || preference == null) return false;
      await _push('split_preferences', {
        ..._preferenceRow(preference),
        'active_split_id': alternate['id'],
      }, account);
    }
    await _push('splits', _splitRow(target), account);
    return true;
  }

  Future<void> _pushWeek(TrainingWeek original, _SyncAccount account) async {
    var week = original;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await _push('training_weeks', _weekRow(week), account);
        return;
      } on PostgrestException catch (error) {
        if (error.code != '23505' || attempt == 2) rethrow;
        // Refresh all competing weeks, retaining the rejected local week ID.
        await _pull('training_weeks', account, full: true);
        final numbers = HiveService.weeksForBlock(
          week.splitId,
          week.blockId,
        ).map((w) => w.number);
        final next = numbers.fold<int>(0, (max, n) => n > max ? n : max) + 1;
        week = week.copyWith(
          number: next,
          updatedAt: SyncClock.now(),
          dirty: true,
        );
        await _checked(
          HiveService.persistTrainingWeekRebase(week, ownerId: account.id),
          account,
        );
      }
    }
  }

  /// [allowDeletedWeek] accepts a live session or progress row whose week is
  /// deleted, for the one case [_survivesDeletedWeek] describes.
  void _validateRow(
    String table,
    Map<String, dynamic> row,
    String owner, {
    bool allowDeletedWeek = false,
  }) {
    if (row['user_id'] != owner) {
      throw SyncRowRejected('Remote row has the wrong owner.');
    }
    if (table == 'exercise_definitions') {
      ExerciseDefinition.fromJson({
        ...Map<String, dynamic>.from(row['data'] as Map),
        'id': row['id'],
        'userId': owner,
      });
      return;
    }
    if (table == 'splits') return;
    final splitId =
        (table == 'split_preferences'
                ? row['active_split_id']
                : row['split_id'])
            as String;
    final split = HiveService.getSplitById(splitId);
    if (split == null ||
        split.userId != owner ||
        (row['deleted_at'] == null && split.deletedAt != null)) {
      throw SyncRowRejected('The owning split is unavailable. Retry sync.');
    }
    if (table == 'training_weeks') {
      final parent = HiveService.getTrainingBlockById(
        row['block_id'] as String,
      );
      if (parent == null ||
          parent.splitId != splitId ||
          parent.userId != owner ||
          (row['deleted_at'] == null && parent.deletedAt != null)) {
        throw SyncRowRejected('The owning block is unavailable. Retry sync.');
      }
    }
    if (table == 'workout_progress' ||
        (table == 'workout_sessions' && row['training_week_id'] != null)) {
      final week = HiveService.getTrainingWeekById(
        (table == 'workout_progress'
                ? row['active_week_id']
                : row['training_week_id'])
            as String,
      );
      if (week == null ||
          week.splitId != splitId ||
          week.userId != owner ||
          (row['deleted_at'] == null &&
              week.deletedAt != null &&
              !allowDeletedWeek)) {
        throw SyncRowRejected(
          'The linked training week is unavailable. Retry sync.',
        );
      }
      if (table == 'workout_sessions' && week.number != row['week_number']) {
        throw SyncRowRejected(
          'The session week label conflicts with its link.',
        );
      }
    }
    if (table == 'training_blocks' &&
        row['planned_week_count'] != null &&
        (row['planned_week_count'] is! int ||
            (row['planned_week_count'] as int) < 1)) {
      throw SyncRowRejected('Invalid intended block length.');
    }
    if (table == 'workout_progress') {
      for (final id in (row['available_week_ids'] as List?) ?? []) {
        final week = HiveService.getTrainingWeekById(id as String);
        if (week == null || week.splitId != splitId || week.userId != owner) {
          throw SyncRowRejected(
            'An available training week is unavailable. Retry sync.',
          );
        }
      }
      final plan = HiveService.getPlanById(row['plan_id'] as String);
      if (plan == null ||
          plan.splitId != splitId ||
          plan.userId != owner ||
          (row['deleted_at'] == null && plan.deletedAt != null)) {
        throw SyncRowRejected('The progress plan is unavailable. Retry sync.');
      }
    }
  }

  bool _dominatedByParentDeletion(
    String table,
    Map<String, dynamic> row,
    String owner,
  ) {
    if (table == 'splits' ||
        table == 'exercise_definitions' ||
        row['deleted_at'] != null ||
        row['user_id'] != owner) {
      return false;
    }
    final splitId =
        (table == 'split_preferences'
                ? row['active_split_id']
                : row['split_id'])
            as String;
    final split = HiveService.getSplitById(splitId);
    if (split != null && split.userId == owner && split.deletedAt != null) {
      return true;
    }
    if (table == 'training_weeks') {
      final block = HiveService.getTrainingBlockById(row['block_id'] as String);
      if (block != null &&
          block.userId == owner &&
          block.splitId == splitId &&
          block.deletedAt != null) {
        return true;
      }
    }
    if (table == 'workout_progress') {
      final plan = HiveService.getPlanById(row['plan_id'] as String);
      if (plan != null &&
          plan.userId == owner &&
          plan.splitId == splitId &&
          plan.deletedAt != null) {
        return true;
      }
    }
    if (table == 'workout_sessions' || table == 'workout_progress') {
      final weekId =
          (table == 'workout_progress'
                  ? row['active_week_id']
                  : row['training_week_id'])
              as String?;
      final week =
          weekId == null ? null : HiveService.getTrainingWeekById(weekId);
      if (week != null &&
          week.userId == owner &&
          week.splitId == splitId &&
          week.deletedAt != null) {
        return !_survivesDeletedWeek(table, row, owner);
      }
    }
    return false;
  }

  /// A live row the server holds under a deleted week is normally stale and is
  /// skipped. It is not when this device has a live row with the same id (and,
  /// for progress, a live plan): that row is either being rescued or was
  /// rescued already, and the server's version may be newer than the one this
  /// device rescued. Applying it lets last-write-wins pick the newest version,
  /// and the normalisation which ends the cycle rescues that one, so the next
  /// push wins on the server instead of losing there as a silent no-op for
  /// ever.
  bool _survivesDeletedWeek(
    String table,
    Map<String, dynamic> row,
    String owner,
  ) {
    final id = row['id'] as String;
    if (table == 'workout_sessions') {
      final local = HiveService.getSessionById(id);
      return local != null &&
          local.userId == owner &&
          local.splitId == row['split_id'] &&
          local.deletedAt == null;
    }
    final local = HiveService.getWorkoutProgressById(id);
    final plan = HiveService.getPlanById(row['plan_id'] as String);
    return local != null &&
        local.userId == owner &&
        local.splitId == row['split_id'] &&
        local.deletedAt == null &&
        plan != null &&
        plan.userId == owner &&
        plan.deletedAt == null;
  }

  /// Applies a row the server sent: pulled, returned by a procedure, or (with
  /// [acknowledged]) the stored row the server answered one of this device's
  /// uploads with.
  Future<void> _applyRow(
    String table,
    Map<String, dynamic> row,
    String owner, {
    bool acknowledged = false,
  }) async {
    // A durable parent deletion already represents the outcome for stale live
    // descendants. Do not resurrect them or block uploading the pending delete.
    if (_dominatedByParentDeletion(table, row, owner)) return;
    _validateRow(
      table,
      row,
      owner,
      allowDeletedWeek:
          row['deleted_at'] == null &&
          (table == 'workout_sessions' || table == 'workout_progress') &&
          _survivesDeletedWeek(table, row, owner),
    );
    final id = (row['id'] ?? row['user_id']) as String;
    final local = _localRow(table, id);
    final localTime = _parseTs(local?['updated_at']);
    final remoteTime = _editTime(row, local: localTime);
    // Stamps only decide against a change this device has not uploaded yet.
    // A row with no pending change is the server's version as of an earlier
    // sync, and the server has resolved every conflict since, so its current
    // version is the answer (the rules below still keep tombstones and
    // merges).
    var wins =
        acknowledged ||
        row['deleted_at'] != null ||
        local == null ||
        localTime == null ||
        !_pendingLocally(table, id) ||
        (remoteTime != null && !localTime.isAfter(remoteTime));
    if (table == 'exercise_definitions' &&
        (row['data'] as Map)['mergedIntoId'] != null &&
        (local?['data'] as Map?)?['mergedIntoId'] == null) {
      wins = true;
    }
    if (table == 'exercise_definitions' &&
        (local?['data'] as Map?)?['mergedIntoId'] != null &&
        (row['data'] as Map)['mergedIntoId'] == null) {
      wins = false;
    }
    if (local?['deleted_at'] != null && row['deleted_at'] == null) wins = false;
    if (table == 'workout_progress' &&
        local != null &&
        local['deleted_at'] == null &&
        row['deleted_at'] == null &&
        localTime == remoteTime) {
      wins =
          (row['revision'] as String).compareTo(local['revision'] as String) >=
          0;
    }
    if (table == 'workout_progress' &&
        local != null &&
        local['revision'] ==
            initialProgressRevision(
              local['split_id'] as String,
              local['plan_id'] as String,
            )) {
      wins = row['deleted_at'] != null || local['deleted_at'] == null;
    }
    if (_isBootstrap(table, id) && local?['deleted_at'] == null) wins = true;
    // A block's duration resolves on its own clock (see mergeBlockDuration)
    // rather than by the row's last-write-wins: a rename must not undo an
    // extension, nor an extension a rename. Against a server which has not
    // reached schema 4 there is no clock to compare, so the count only grows,
    // as it always has.
    final clockAware = _schemaFor(owner) >= 4;
    BlockDuration? merged;
    if (table == 'training_blocks' &&
        local != null &&
        local['user_id'] == owner &&
        local['split_id'] == row['split_id'] &&
        local['deleted_at'] == null &&
        row['deleted_at'] == null) {
      final block = HiveService.getTrainingBlockById(id)!;
      final localCount =
          block.plannedWeekCount ??
          HiveService.weeksForBlock(row['split_id'] as String, id).fold<int>(
            1,
            (highest, w) => w.number > highest ? w.number : highest,
          );
      final remoteCount = row['planned_week_count'] as int?;
      final remoteClock = _editTime(
        row,
        column: 'planned_week_count_updated_at',
        local: block.plannedWeekCountUpdatedAt,
      );
      merged = mergeBlockDuration(
        (
          count: localCount,
          changedAt: clockAware ? block.plannedWeekCountUpdatedAt : null,
        ),
        (count: remoteCount, changedAt: clockAware ? remoteClock : null),
      );
      final differsFromRemote =
          merged.count != remoteCount ||
          (clockAware && !_sameInstant(merged.changedAt, remoteClock));
      if (!wins) {
        final differsFromLocal =
            merged.count != localCount ||
            !_sameInstant(merged.changedAt, block.plannedWeekCountUpdatedAt);
        if (differsFromLocal) {
          await HiveService.putTrainingBlockRaw(
            block.copyWith(
              plannedWeekCount: merged.count,
              plannedWeekCountUpdatedAt: merged.changedAt,
              dirty:
                  block.dirty == true || differsFromRemote ? true : block.dirty,
            ),
          );
        }
      }
    }
    if (!wins) return;
    switch (table) {
      case 'exercise_definitions':
        await ExerciseCatalog.put(
          ExerciseDefinition.fromJson({
            ...Map<String, dynamic>.from(row['data'] as Map),
            'id': id,
            'userId': owner,
            'updatedAt': remoteTime?.toIso8601String(),
            'dirty': false,
          }),
        );
      case 'splits':
        final value = Split(
          id: id,
          userId: owner,
          name: row['name'] as String,
          createdAt: _parseTs(row['created_at'])!,
          updatedAt: remoteTime,
          deletedAt: _parseTs(row['deleted_at']),
          dirty: false,
        );
        await HiveService.putSplitRaw(value);
        if (value.deletedAt != null) await _tombstoneSplitChildren(value);
      case 'training_blocks':
        final duration = merged?.count ?? row['planned_week_count'] as int?;
        final remoteClock = _editTime(
          row,
          column: 'planned_week_count_updated_at',
          local:
              local == null
                  ? null
                  : _parseTs(local['planned_week_count_updated_at']),
        );
        final clock =
            merged != null
                ? merged.changedAt
                : (clockAware ? remoteClock : null);
        final repairDuration =
            merged != null &&
            (duration != row['planned_week_count'] ||
                (clockAware && !_sameInstant(clock, remoteClock)));
        await HiveService.putTrainingBlockRaw(
          TrainingBlock(
            id: id,
            splitId: row['split_id'] as String,
            name: row['name'] as String,
            plannedWeekCount: duration,
            plannedWeekCountUpdatedAt: clock,
            position: row['position'] as int,
            createdAt: _parseTs(row['created_at'])!,
            updatedAt:
                repairDuration && remoteTime == null
                    ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
                    : remoteTime,
            deletedAt: _parseTs(row['deleted_at']),
            userId: owner,
            dirty: repairDuration,
          ),
        );
      case 'training_weeks':
        final remoteWeek = TrainingWeek(
          id: id,
          splitId: row['split_id'] as String,
          blockId: row['block_id'] as String,
          number: row['number'] as int,
          createdAt: _parseTs(row['created_at'])!,
          updatedAt: remoteTime,
          deletedAt: _parseTs(row['deleted_at']),
          userId: owner,
          dirty: false,
        );
        if (local != null && local['number'] != remoteWeek.number) {
          await HiveService.persistTrainingWeekRebase(
            remoteWeek,
            ownerId: owner,
          );
        } else {
          await HiveService.putTrainingWeekRaw(remoteWeek);
        }
      case 'workout_plans':
        final data = _canonicalData(row, ['id', 'splitId']);
        final value = WorkoutPlan.fromJson(data);
        value.userId = owner;
        value.updatedAt = remoteTime;
        value.deletedAt = _parseTs(row['deleted_at']);
        value.dirty = false;
        await HiveService.putPlanRaw(value);
      case 'workout_sessions':
        final data = _canonicalData(row, [
          'id',
          'splitId',
          'planId',
          'trainingWeekId',
        ]);
        final value = WorkoutSession.fromJson(data);
        value.userId = owner;
        value.updatedAt = remoteTime;
        value.deletedAt = _parseTs(row['deleted_at']);
        value.dirty = false;
        await HiveService.putSessionRaw(value);
      case 'workout_progress':
        await HiveService.putWorkoutProgressRaw(
          WorkoutProgress(
            id: id,
            splitId: row['split_id'] as String,
            planId: row['plan_id'] as String,
            activeWeekId: row['active_week_id'] as String,
            availableWeekIds:
                (row['available_week_ids'] as List?)?.cast<String>(),
            state: row['state'] as String,
            revision: row['revision'] as String,
            updatedAt: remoteTime,
            deletedAt: _parseTs(row['deleted_at']),
            userId: owner,
            dirty: false,
          ),
        );
      case 'split_preferences':
        await HiveService.putSplitPreferenceRaw(
          SplitPreference(
            userId: owner,
            activeSplitId: row['active_split_id'] as String,
            updatedAt: remoteTime,
            dirty: false,
          ),
        );
    }
  }

  Future<void> _tombstoneSplitChildren(Split split) async {
    final deleted = split.deletedAt!;
    for (final b in HiveService.getAllTrainingBlocksRaw().where(
      (r) => r.splitId == split.id && r.deletedAt == null,
    )) {
      await HiveService.putTrainingBlockRaw(
        b.copyWith(deletedAt: deleted, dirty: true),
      );
    }
    for (final w in HiveService.getAllTrainingWeeksRaw().where(
      (r) => r.splitId == split.id && r.deletedAt == null,
    )) {
      await HiveService.putTrainingWeekRaw(
        w.copyWith(deletedAt: deleted, dirty: true),
      );
    }
    for (final p in HiveService.getAllWorkoutProgressRaw().where(
      (r) => r.splitId == split.id && r.deletedAt == null,
    )) {
      await HiveService.putWorkoutProgressRaw(
        p.copyWith(deletedAt: deleted, dirty: true),
      );
    }
    for (final p in HiveService.getAllPlansRaw().where(
      (r) => r.splitId == split.id && r.deletedAt == null,
    )) {
      await HiveService.putPlanRaw(p.copyWith(deletedAt: deleted, dirty: true));
    }
    for (final session in HiveService.getAllSessionsRaw().where(
      (r) => r.splitId == split.id && r.deletedAt == null,
    )) {
      await HiveService.putSessionRaw(
        session.copyWith(deletedAt: deleted, dirty: true),
      );
    }
  }

  Map<String, dynamic> _canonicalData(
    Map<String, dynamic> row,
    List<String> links,
  ) {
    final data = Map<String, dynamic>.from(row['data'] as Map);
    const columns = {
      'id': 'id',
      'splitId': 'split_id',
      'planId': 'plan_id',
      'trainingWeekId': 'training_week_id',
    };
    for (final link in links) {
      final canonical = row[columns[link]];
      if (data[link] != null && data[link] != canonical) {
        throw SyncRowRejected('Conflicting remote $link.');
      }
      data[link] = canonical;
    }
    return data;
  }

  static String _ts(DateTime? value) =>
      (value ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true))
          .toUtc()
          .toIso8601String();
  Map<String, dynamic> _exerciseRow(ExerciseDefinition d) => {
    'id': d.id,
    'user_id': d.userId,
    'updated_at': _ts(d.updatedAt),
    'data': {
      'id': d.id,
      'name': d.name,
      'aliases': d.aliases,
      'category': d.category,
      'builtIn': d.builtIn,
      'mergedIntoId': d.mergedIntoId,
    },
  };
  Map<String, dynamic> _splitRow(Split r) => {
    'id': r.id,
    'user_id': r.userId,
    'name': r.name,
    'created_at': _ts(r.createdAt),
    'updated_at': _ts(r.updatedAt ?? r.createdAt),
    'deleted_at': r.deletedAt == null ? null : _ts(r.deletedAt),
  };
  Map<String, dynamic> _blockRow(TrainingBlock r) => {
    'id': r.id,
    'user_id': r.userId,
    'split_id': r.splitId,
    'name': r.name,
    'position': r.position,
    'planned_week_count': r.plannedWeekCount,
    // An older server has no such column, so sending it fails every block
    // upsert. It is sent only once schema 4 was negotiated for the owner.
    if (_schemaFor(r.userId) >= 4)
      'planned_week_count_updated_at':
          r.plannedWeekCountUpdatedAt == null
              ? null
              : _ts(r.plannedWeekCountUpdatedAt),
    'created_at': _ts(r.createdAt),
    'updated_at': _ts(r.updatedAt),
    'deleted_at': r.deletedAt == null ? null : _ts(r.deletedAt),
  };
  Map<String, dynamic> _weekRow(TrainingWeek r) => {
    'id': r.id,
    'user_id': r.userId,
    'split_id': r.splitId,
    'block_id': r.blockId,
    'number': r.number,
    'created_at': _ts(r.createdAt),
    'updated_at': _ts(r.updatedAt),
    'deleted_at': r.deletedAt == null ? null : _ts(r.deletedAt),
  };
  Map<String, dynamic> _planRow(WorkoutPlan r) => {
    'id': r.id,
    'user_id': r.userId,
    'split_id': r.splitId,
    'name': r.name,
    'plan_color': r.planColor,
    'data': r.toJson(),
    'updated_at': _ts(r.updatedAt),
    'deleted_at': r.deletedAt == null ? null : _ts(r.deletedAt),
  };
  Map<String, dynamic> _sessionRow(WorkoutSession r) => {
    'id': r.id,
    'user_id': r.userId,
    'split_id': r.splitId,
    'plan_id': r.planId,
    'training_week_id': r.trainingWeekId,
    'plan_name': r.planName,
    'week_number': r.weekNumber,
    'date': _ts(r.date),
    'data': r.toJson(),
    'updated_at': _ts(r.updatedAt ?? r.date),
    'deleted_at': r.deletedAt == null ? null : _ts(r.deletedAt),
  };
  Map<String, dynamic> _progressRow(WorkoutProgress r) => {
    'id': r.id,
    'user_id': r.userId,
    'split_id': r.splitId,
    'plan_id': r.planId,
    'active_week_id': r.activeWeekId,
    'available_week_ids': r.availableWeekIds,
    'state': r.state,
    'revision': r.revision,
    'updated_at': _ts(r.updatedAt),
    'deleted_at': r.deletedAt == null ? null : _ts(r.deletedAt),
  };
  Map<String, dynamic> _preferenceRow(SplitPreference r) => {
    'user_id': r.userId,
    'active_split_id': r.activeSplitId,
    'updated_at': _ts(r.updatedAt),
  };

  Map<String, dynamic>? _localRow(String table, String id) {
    switch (table) {
      case 'exercise_definitions':
        final d = ExerciseCatalog.stored.where((d) => d.id == id).firstOrNull;
        return d == null ? null : _exerciseRow(d);
      case 'splits':
        final r = HiveService.getSplitById(id);
        return r == null ? null : _splitRow(r);
      case 'training_blocks':
        final r = HiveService.getTrainingBlockById(id);
        return r == null ? null : _blockRow(r);
      case 'training_weeks':
        final r = HiveService.getTrainingWeekById(id);
        return r == null ? null : _weekRow(r);
      case 'workout_plans':
        final r = HiveService.getPlanById(id);
        return r == null ? null : _planRow(r);
      case 'workout_sessions':
        final r = HiveService.getSessionById(id);
        return r == null ? null : _sessionRow(r);
      case 'workout_progress':
        final r = HiveService.getWorkoutProgressById(id);
        return r == null ? null : _progressRow(r);
      case 'split_preferences':
        final r = HiveService.getSplitPreference(id);
        return r == null ? null : _preferenceRow(r);
      default:
        throw StateError('Unknown sync table.');
    }
  }

  Future<void> _markClean(String table, String id) async {
    switch (table) {
      case 'exercise_definitions':
        final d = ExerciseCatalog.getById(id)!;
        await ExerciseCatalog.put(d.copyWith(dirty: false));
      case 'splits':
        await HiveService.clearSplitDirty(id);
      case 'workout_plans':
        await HiveService.clearPlanDirty(id);
      case 'workout_sessions':
        await HiveService.clearSessionDirty(id);
      case 'split_preferences':
        await HiveService.clearSplitPreferenceDirty(id);
      case 'training_blocks':
        final row = HiveService.getTrainingBlockById(id)!;
        await HiveService.putTrainingBlockRaw(row.copyWith(dirty: false));
      case 'training_weeks':
        final row = HiveService.getTrainingWeekById(id)!;
        await HiveService.putTrainingWeekRaw(row.copyWith(dirty: false));
      case 'workout_progress':
        final row = HiveService.getWorkoutProgressById(id)!;
        await HiveService.putWorkoutProgressRaw(row.copyWith(dirty: false));
    }
  }

  bool _rowMatches(Map<String, dynamic> sent, Map<String, dynamic> saved) =>
      sent.entries.every(
        (e) =>
            [
                  'updated_at',
                  'created_at',
                  'deleted_at',
                  'date',
                  'planned_week_count_updated_at',
                ].contains(e.key)
                ? _parseTs(e.value) == _parseTs(saved[e.key])
                : _same(e.value, saved[e.key]),
      );
  bool _same(Object? a, Object? b) {
    if (a is Map && b is Map) {
      return a.length == b.length &&
          a.keys.every((key) => b.containsKey(key) && _same(a[key], b[key]));
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_same(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  /// DateTime equality also compares the UTC flag; Hive hands back local times.
  static bool _sameInstant(DateTime? a, DateTime? b) =>
      a == null || b == null ? a == b : a.isAtSameMomentAs(b);

  DateTime? _parseTs(dynamic value) =>
      value == null ? null : DateTime.parse(value as String).toUtc();

  @visibleForTesting
  static String? maxSequence(String? current, dynamic candidate) =>
      _maxSequence(current, candidate);

  static String? _maxSequence(String? current, dynamic candidate) {
    if (candidate == null) return current;
    final value = candidate.toString();
    if (current == null) return value;

    final currentDt = DateTime.tryParse(current);
    final valueDt = DateTime.tryParse(value);
    if (currentDt != null &&
        valueDt != null &&
        (value.contains('T') || current.contains('T'))) {
      return valueDt.isAfter(currentDt) ? value : current;
    }

    final currentInt = BigInt.tryParse(current);
    final valueInt = BigInt.tryParse(value);
    if (currentInt != null && valueInt != null) {
      return valueInt > currentInt ? value : current;
    }

    if (currentDt != null && valueDt != null) {
      return valueDt.isAfter(currentDt) ? value : current;
    }

    return value.compareTo(current) > 0 ? value : current;
  }
}
