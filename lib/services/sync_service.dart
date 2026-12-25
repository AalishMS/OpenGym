import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/exercise_definition.dart';
import '../models/split.dart';
import '../models/split_preference.dart';
import '../models/training_block.dart';
import '../models/training_week.dart';
import '../models/workout_plan.dart';
import '../models/workout_progress.dart';
import '../models/workout_session.dart';
import '../utils/split_identity.dart';
import '../utils/training_block_identity.dart';
import 'adopt_local_data.dart';
import 'exercise_catalog.dart';
import 'hive_service.dart';
import 'split_install_target.dart';
import 'supabase_service.dart';
import 'sync_clock.dart';
import 'training_block_graph.dart';
import 'training_block_lifecycle.dart';
import 'training_block_migration.dart';
import 'training_block_restore.dart';
import 'training_row_rules.dart';
import 'workout_progression_service.dart';

// Every file that syncs stamps edits with SyncClock, so it comes with SyncService.
export 'sync_clock.dart' show SyncClock;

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

enum SyncRequiredReason {
  /// The sync could not finish: no connection, or the server failed.
  offline,

  /// The server asks for a newer app before this account can sync.
  updateRequired,

  /// The sync finished, but rows pulled from the server could not be applied
  /// here, so this device's copy is incomplete.
  unappliedServerRows,
}

/// An action that changes data on every device (restoring a backup, clearing
/// a split) needs this device to be up to date with the server first, and it
/// could not be.
class SyncRequiredException implements Exception {
  final SyncRequiredReason reason;
  const SyncRequiredException(this.reason);

  String get message => switch (reason) {
    SyncRequiredReason.offline =>
      "Couldn't reach the server. Connect to the internet and try again, so "
          'this reaches your other devices too.',
    SyncRequiredReason.updateRequired =>
      'Update OpenGym first, so this reaches your other devices too.',
    SyncRequiredReason.unappliedServerRows =>
      "Some changes from your other devices couldn't be applied here yet, so "
          'this could undo them. Tap Retry in Settings, or update OpenGym, '
          'then try again.',
  };

  @override
  String toString() => 'SyncRequiredException($message)';
}

/// The account changed while a sync was running. Its own type, so that a
/// row's own failure (a StateError, say) can be set aside without ever
/// mistaking an account change for one.
class _SyncAccountChanged implements Exception {
  const _SyncAccountChanged();

  @override
  String toString() => 'The sync account changed.';
}

/// The sync stopped for a local change ([SyncService._giveWay]).
class _SyncGaveWay implements Exception {
  const _SyncGaveWay();

  @override
  String toString() => 'The sync gave way to a local change.';
}

enum _SyncOutcome {
  finished,
  failed,

  /// Stopped for a local change, and will run again after it.
  gaveWay,
}

class _SyncAccount {
  final String id;
  final int generation;
  _SyncAccount(this.id) : generation = SupabaseService.accountGeneration;
  bool get current =>
      SupabaseService.currentUserId == id &&
      SupabaseService.accountGeneration == generation;
  void check() {
    if (!current) throw const _SyncAccountChanged();
  }
}

/// Whole-row LWW sync over the existing Hive graph. Table pulls use bounded
/// pages; full reconciliation repairs commits whose timestamps precede a cursor.
class SyncService {
  SyncService._();
  static final SyncService instance = SyncService._();
  static const _pageSize = 500;

  /// The most rows one upload request carries, and about the most bytes of
  /// JSON. A row larger than that goes on its own.
  @visibleForTesting
  static int uploadBatchRows = 100;
  @visibleForTesting
  static int uploadBatchBytes = 512 * 1024;

  /// A page of pulled workouts at least this long is decoded, and its
  /// workouts built, in a background isolate.
  @visibleForTesting
  static int isolatePageRows = 64;

  /// How many pulled workouts are applied between two writes to Hive.
  static const _applyBatch = 50;

  /// How many rows one request fetches by id.
  static const _byIdBatch = 100;

  /// Workouts a background isolate built from pulled rows, by row.
  final Expando<WorkoutSession> _prebuilt = Expando('pulled workouts');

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
  Future<_SyncOutcome>? _activeSync;
  Future<void>? _exclusiveMutation;
  Timer? _debounce;

  /// How long after an edit its sync starts.
  @visibleForTesting
  static Duration syncDelay = const Duration(seconds: 2);

  /// Completed once a local change waits for the running sync. Null while
  /// none runs, or while one runs that somebody waits for: that one finishes.
  Completer<void>? _changeWaits;

  /// Whether this device's rows are whole: as they were before the running
  /// sync, or as the normalisation after a pull left them. False from the
  /// first row a pull alters until that normalisation, because the rest of
  /// what another device did may still be on the server. The sync gives way
  /// to a local change only while this is true.
  bool _whole = true;

  /// How many pulled rows were compared to decide [_whole].
  int _rowsCompared = 0;

  /// Whether a sync gave way, or one that was due was put off, and none has
  /// started since.
  bool _syncOwed = false;
  final StreamController<void> _changes = StreamController<void>.broadcast();
  final StreamController<void> _statusChanges =
      StreamController<void>.broadcast();
  String? _lastSuccessfulUserId;
  String? _lastFailedUserId;
  String? _upgradeRequiredUserId;

  /// This device's changes the last sync of [_uploadRejectedUserId] set aside,
  /// by `table/id`, with the reason. They stay pending, so the next sync tries
  /// them again; it clears this when it starts.
  final Map<String, String> _uploadRejected = {};
  String? _uploadRejectedUserId;

  /// Rows pulled from the server that this device could not apply, per
  /// account, by `table/id`, with the reason. The pull cursor moves past them,
  /// so they are kept (in SharedPreferences, [_pullRejectedKey]) and fetched
  /// again by id on every sync until they apply.
  final Map<String, Map<String, String>> _pullRejected = {};
  static String _pullRejectedKey(String user) => 'sync_pull_rejected_$user';

  /// Each block's length as the server last had it, per account, by block id
  /// ([_seenLengthsKey]). A block whose count and clock still match was not
  /// resized here, so its length is not this device's to contend for: it takes
  /// the server's, and an upload leaves the length out.
  final Map<String, Map<String, ({int? count, DateTime? clock})>> _seenLengths =
      {};
  static String _seenLengthsKey(String user) => 'sync_block_lengths_$user';

  /// Whether the server judges each edit on its own clock
  /// (`20261203130000_server_clock_conflicts.sql`): a row's edit time is then
  /// the earlier of its stamp and when the server accepted it, and this device
  /// decides conflicts the same way. Asked at the start of every sync and
  /// remembered ([_judgesKey]), so a cold start does not begin from "no".
  bool _serverJudgesEditTimes = false;

  /// The server's clock as this sync cycle measured it, before any pull; null
  /// against a server without `sync_clock`.
  DateTime? _serverClock;
  static const _judgesKey = 'sync_server_judges_edit_times';

  /// Whether the server answered `sync_clock` the last time it was asked.
  bool get serverJudgesEditTimes => _serverJudgesEditTimes;

  /// The rows the current account could not sync, by `table/id`, with the
  /// reason: this device's changes the last sync set aside, and rows from the
  /// server that could not be applied here.
  Map<String, String> get rejectedRows {
    final user = SupabaseService.currentUserId;
    if (user == null) return const {};
    return Map.unmodifiable({
      ...?_pullRejected[user],
      if (_uploadRejectedUserId == user) ..._uploadRejected,
    });
  }

  /// How many rows of the current account could not sync ([rejectedRows]).
  int get rejectedCount => rejectedRows.length;

  /// Splits of the current account the server refused because the account
  /// already has its five (`enforce_split_limit`). Each stays on this device
  /// with everything in it, and the next sync after a split is deleted
  /// uploads it.
  Set<String> get splitsOverLimit => {
    for (final MapEntry(:key, :value) in rejectedRows.entries)
      if (key.startsWith('splits/') && isSplitLimitRefusal(value))
        key.substring('splits/'.length),
  };

  /// Whether [reason], as [rejectedRows] gives it, is the server's split
  /// limit. Older servers raise it as P0001, newer ones as 23514.
  static bool isSplitLimitRefusal(String reason) =>
      reason.contains('at most 5 active splits');

  /// Whether rows pulled from the server for the current account could not
  /// be applied here. Restoring or clearing would then work from an incomplete
  /// copy, so they wait until these apply.
  bool get hasUnappliedServerRows {
    final user = SupabaseService.currentUserId;
    return user != null && (_pullRejected[user]?.isNotEmpty ?? false);
  }

  /// The training schema each account last negotiated with the server: the
  /// highest of [_schemaLevels] it accepts. Absent until known.
  final Map<String, int> _schemaByUser = {};
  static const String _schemaHeader = 'x-opengym-training-schema';
  static String _schemaKey(String user) => 'training_schema_$user';
  Stream<void> get changes => _changes.stream;
  Stream<void> get statusChanges => _statusChanges.stream;
  SupabaseClient get _db => SupabaseService.client;

  /// Off in tests that sync an account without preparing it first.
  @visibleForTesting
  static bool requirePreparedAccount = true;

  /// An account syncs only once its cache has been prepared on this device:
  /// not between a sign-in and its preparation, and not under the
  /// password-reset screen, where the app (and so the preparation) waits.
  bool get _canSync =>
      SupabaseService.isConfigured &&
      SupabaseService.currentUserId != null &&
      (!requirePreparedAccount || AdoptLocalData.isPreparedForCurrentUser);

  SyncStatus get status {
    final user = SupabaseService.currentUserId;
    if (user == null) return SyncStatus.savedOnDevice;
    if (_upgradeRequiredUserId == user) return SyncStatus.upgradeRequired;
    if (_lastFailedUserId == user) return SyncStatus.retryableError;
    if (rejectedRows.isNotEmpty) return SyncStatus.notAllSynced;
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
  /// server to disagree with. [changes] fires when this flips from false to
  /// true.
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
    _uploadRejected.clear();
    _uploadRejectedUserId = null;
    _pullRejected.clear();
    _seenLengths.clear();
  }

  /// Loads the levels remembered from earlier runs so the answer is right
  /// before the first sync of a session, and the clock offset measured last,
  /// so edits made before that sync are stamped on the server's clock.
  Future<void> restoreNegotiatedSchemas() async {
    await SyncClock.restore();
    final prefs = await SharedPreferences.getInstance();
    _serverJudgesEditTimes = prefs.getBool(_judgesKey) ?? false;
    for (final key in prefs.getKeys()) {
      if (key.startsWith('sync_pull_rejected_')) {
        _pullRejected[key.substring(
          'sync_pull_rejected_'.length,
        )] = _decodeRejected(prefs.getString(key));
        continue;
      }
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

  /// The levels this app can sync at, newest first. 5 keeps out apps that
  /// would erase the settings nested inside exercises
  /// (20261222130000_nested_exercise_settings_gate.sql), 4 has the block
  /// lifecycle (20261116120000_block_lifecycle.sql).
  static const List<int> _schemaLevels = [5, 4, 3];

  /// Asks for each of [_schemaLevels] in turn: a server without a level's
  /// migration refuses it with PT426 and accepts the one below. If all are
  /// refused the account needs a newer app than this one, so the first PT426
  /// is thrown and the update-required state is kept.
  Future<int> _negotiateSchema(_SyncAccount account) async {
    PostgrestException? refused;
    for (final level in _schemaLevels) {
      try {
        return await _activateSchema(account, level);
      } on PostgrestException catch (error) {
        if (error.code != 'PT426') rethrow;
        refused ??= error;
      }
    }
    throw refused!;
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
    final capability = await _asked(
      _db.rpc<dynamic>('activate_training_schema'),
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
    _debounce = Timer(syncDelay, () {
      _debounce = null;
      unawaited(syncNow(givesWay: true));
    });
    _statusChanges.add(null);
  }

  /// Runs [mutation] with no sync and no other such change under way. A sync
  /// that may give way does so as soon as this device's rows are whole
  /// ([_whole]), rather than keep the change waiting for the network, and
  /// runs again afterwards.
  Future<T> runExclusiveLocalMutation<T>(Future<T> Function() mutation) async {
    while (true) {
      final earlier = _exclusiveMutation;
      if (earlier != null) {
        await earlier;
        continue;
      }
      final sync = _activeSync;
      if (sync == null) break;
      final waits = _changeWaits;
      if (waits != null && !waits.isCompleted) waits.complete();
      await sync;
    }
    if (_debounce != null) {
      _debounce!.cancel();
      _debounce = null;
      _syncOwed = true;
    }
    final completer = Completer<void>();
    _exclusiveMutation = completer.future;
    try {
      return await mutation();
    } finally {
      _exclusiveMutation = null;
      completer.complete();
      if (_syncOwed) scheduleSync();
    }
  }

  /// Runs a sync, or joins the one running. With [givesWay] it steps aside
  /// for a local change that would otherwise wait for it, and runs again
  /// after that change; pass it where nobody waits for the result.
  Future<void> syncNow({
    bool fullReconciliation = false,
    bool givesWay = false,
  }) => _sync(fullReconciliation, givesWay: givesWay);

  /// [syncNow], and whether a sync finished. One that set rows aside still
  /// finished.
  Future<bool> _sync(bool fullReconciliation, {bool givesWay = false}) async {
    if (!_canSync) return false;
    // Every change queued before this goes first, not only the one running.
    while (_exclusiveMutation != null) {
      await _exclusiveMutation;
    }
    // One of them may have signed the account out.
    if (!_canSync) return false;
    final active = _activeSync;
    if (active != null) {
      final outcome = await active;
      if (fullReconciliation ||
          (outcome == _SyncOutcome.gaveWay && !givesWay)) {
        return _sync(fullReconciliation);
      }
      return outcome == _SyncOutcome.finished;
    }
    _syncOwed = false;
    _whole = true;
    _rowsCompared = 0;
    _changeWaits = givesWay ? Completer<void>() : null;
    final sync = _runSyncCycle(fullReconciliation);
    _activeSync = sync;
    _statusChanges.add(null);
    return await sync == _SyncOutcome.finished;
  }

  /// Stops the sync here if a local change waits for it and this device's
  /// rows are whole. Called before each request.
  void _giveWay() {
    if (_whole && (_changeWaits?.isCompleted ?? false)) {
      throw const _SyncGaveWay();
    }
  }

  /// [request], which changes nothing in the account's rows, unless a local
  /// change waits: then the sync stops without its answer, if it may. An
  /// upload is never left like that, since its answer says what the server
  /// stored.
  Future<T> _asked<T>(Future<T> request, _SyncAccount account) async {
    _giveWay();
    final waits = _changeWaits;
    if (waits == null || !_whole) return _checked(request, account);
    final answer = await Future.any<(T,)?>([
      _checked(request, account).then((value) => (value,)),
      waits.future.then((_) => null),
    ]);
    if (answer == null) throw const _SyncGaveWay();
    return answer.$1;
  }

  /// Brings this device up to date with the server before an action that
  /// replaces data on every device: restoring a backup or clearing a split.
  /// Those read what this device holds, so a row only the server has would
  /// otherwise come back on the next pull, and a row another device deleted
  /// would be restored under an identity the server keeps deleted. Throws
  /// [SyncRequiredException] when it cannot, so the action changes nothing.
  /// That includes a sync that finished with rows from the server it could not
  /// apply: a restore would keep the identity of a row another device deleted
  /// (the deletion is the row that failed), and a clear would miss rows only
  /// the server has. This device's own changes that were set aside do not
  /// stop it: the action replaces or tombstones them like any other row.
  /// Does nothing without an account to sync. Call it before taking the
  /// mutation gate: the sync waits for that gate.
  Future<void> syncBeforeReplacing() async {
    if (!_canSync) {
      // Signed in, but the account's cache isn't prepared here yet: what
      // would be replaced can't be checked against the server.
      if (SupabaseService.isConfigured &&
          SupabaseService.currentUserId != null) {
        throw const SyncRequiredException(SyncRequiredReason.offline);
      }
      return;
    }
    final user = SupabaseService.currentUserId;
    final finished = await _sync(true);
    if (!finished || SupabaseService.currentUserId != user) {
      throw SyncRequiredException(
        user != null && _upgradeRequiredUserId == user
            ? SyncRequiredReason.updateRequired
            : SyncRequiredReason.offline,
      );
    }
    if (hasUnappliedServerRows) {
      throw const SyncRequiredException(SyncRequiredReason.unappliedServerRows);
    }
  }

  Future<T> _checked<T>(Future<T> future, _SyncAccount account) async {
    final result = await future;
    account.check();
    return result;
  }

  Future<_SyncOutcome> _runSyncCycle(bool requestedFull) async {
    final user = SupabaseService.currentUserId!;
    final account = _SyncAccount(user);
    final setAsideBefore =
        _uploadRejectedUserId == user
            ? Map.of(_uploadRejected)
            : const <String, String>{};
    _uploadRejected.clear();
    _uploadRejectedUserId = user;
    _HeldRows? before;
    try {
      before = _HeldRows.now();
      final prefs0 = await _checked(SharedPreferences.getInstance(), account);
      _pullRejected[user] ??= _decodeRejected(
        prefs0.getString(_pullRejectedKey(user)),
      );
      _seenLengths[user] ??= _decodeLengths(
        prefs0.getString(_seenLengthsKey(user)),
      );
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
      // Below 5, an older app on this phone may have stored rows without the
      // settings nested in their exercises: it keeps only what it knows, and
      // the row's stamp still matches the server's. Editing such a copy would
      // erase them for good, so every row is read again. Forgotten before the
      // level is saved, so an interrupted sync still does it.
      if (schema >= 5 && (prefs.getInt(_schemaKey(user)) ?? 0) < 5) {
        await _checked(prefs.remove('training_full_pull_$user'), account);
      }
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
      // A server that judges edit times (20261203130000) stamps server_seq
      // when the row changes, under the account lock, so an incremental pull
      // cannot pass a row that commits later. An older server stamps the
      // start of the transaction, which can commit after a pull has passed
      // it: there the small tables are read in full on every sync, and
      // everything once a day, as a backstop.
      final ordered = _serverJudgesEditTimes;
      final orderedKey = _orderedFullPullKey(user);
      // Once a full pull has run against such a server, no row can be missing
      // from this device's copy for want of a pull. The daily backstop then
      // compares workouts by their stamps instead of downloading every one,
      // and every workout is downloaded again once a week, which repairs
      // what a comparison cannot see ([_sweepSessions]).
      final stored = prefs.get(orderedKey);
      final lastWorkoutsFull =
          stored is String ? DateTime.tryParse(stored) : null;
      final sweep =
          full &&
          !requestedFull &&
          lastFull != null &&
          ordered &&
          lastWorkoutsFull != null &&
          DateTime.now().difference(lastWorkoutsFull) < workoutsFullPullEvery;
      if (!ordered && prefs.containsKey(orderedKey)) {
        await _checked(prefs.remove(orderedKey), account);
      }
      // Every split the server has ever had for the account, deleted ones
      // included: splits are pulled in full on every sync.
      final serverSplits = <String>{};
      for (final table in _tables) {
        if (sweep && table == 'workout_sessions') {
          await _sweepSessions(account);
          continue;
        }
        await _pull(
          table,
          account,
          retryHeld: true,
          full:
              full ||
              // The deleted-split check and the provisional My Split need
              // every split id the server has.
              table == 'splits' ||
              // The lengths a block last had on the server must cover every
              // block it has (_lengthChangedHere).
              table == 'training_blocks' ||
              (!ordered &&
                  (table == 'exercise_definitions' ||
                      table == 'training_weeks')),
          seen: table == 'splits' ? serverSplits : null,
        );
        // At once, before any other table: the sooner the cache's names are
        // unique again, the less a stopped sync leaves to the next one.
        if (table == 'splits') {
          await _checked(_settleLocalOnlySplits(user, serverSplits), account);
        }
      }
      await _checked(HiveService.ensureSplitWorkspace(user), account);
      await _checked(
        TrainingBlockMigration().normalizeUnderGate(ownerId: user),
        account,
      );
      _whole = true;
      _rowsCompared = 0;
      final repaired = _HeldRows.now();
      // Each row is uploaded on its own terms: one the server rejects, or
      // that fails validation here, is set aside and the rest still go.
      // Tables go parents first, each in batches (_uploadTable). Splits go
      // one at a time: there are at most a few, and a refused one may free
      // capacity or take a new name before it is sent again (_pushSplit).
      Future<void> upload(String table, Iterable<_Upload> rows) =>
          _uploadTable(table, rows.toList(), account);
      Future<void> push(String table, Map<String, dynamic> row) =>
          _push(table, row, account);
      await upload('exercise_definitions', [
        for (final d in ExerciseCatalog.stored.where((d) => d.dirty))
          _Upload.of('exercise_definitions', _exerciseRow(d), push),
      ]);
      for (final split in HiveService.getDirtySplits(deleted: false)) {
        _giveWay();
        await _unlessRejected(
          'splits',
          split.id,
          () => _pushSplit(split, account),
        );
      }
      await upload('training_blocks', [
        for (final block in HiveService.getAllTrainingBlocksRaw().where(
          (r) => r.dirty == true,
        ))
          _Upload.of('training_blocks', _blockRow(block), push),
      ]);
      await upload('training_weeks', [
        for (final week in HiveService.getAllTrainingWeeksRaw().where(
          (r) => r.dirty == true,
        ))
          _Upload(week.id, _weekRow(week), () => _pushWeek(week, account)),
      ]);
      await upload('workout_plans', [
        for (final plan in HiveService.getDirtyPlans())
          _Upload.of('workout_plans', _planRow(plan), push),
      ]);
      await upload('workout_sessions', [
        for (final session in HiveService.getDirtySessions())
          _Upload.of('workout_sessions', _sessionRow(session), push),
      ]);
      await upload('workout_progress', [
        for (final progress in HiveService.getAllWorkoutProgressRaw().where(
          (r) => r.dirty == true,
        ))
          _Upload.of('workout_progress', _progressRow(progress), push),
      ]);
      for (final preference in HiveService.getDirtySplitPreferences()) {
        _giveWay();
        await _unlessRejected(
          'split_preferences',
          preference.userId,
          () => _push('split_preferences', _preferenceRow(preference), account),
        );
      }
      for (final split in HiveService.getDirtySplits(deleted: true)) {
        _giveWay();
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
      // the single provider refresh published by this cycle. It reads the
      // whole history, so not when every row is as the pass above left it.
      if (repaired.changed(_showsTheSame)) {
        await _checked(
          TrainingBlockMigration().normalizeUnderGate(ownerId: user),
          account,
        );
      }
      if (full) {
        await _checked(
          prefs.setString(
            'training_full_pull_$user',
            DateTime.now().toUtc().toIso8601String(),
          ),
          account,
        );
        if (ordered && !sweep) {
          await _checked(
            prefs.setString(
              orderedKey,
              DateTime.now().toUtc().toIso8601String(),
            ),
            account,
          );
        }
      }
      _lastSuccessfulUserId = user;
      _lastFailedUserId = null;
      _upgradeRequiredUserId = null;
      if (rejectedRows.isNotEmpty) {
        debugPrint(
          'Sync could not sync ${rejectedRows.length} rows: '
          '$rejectedRows',
        );
      }
      return _SyncOutcome.finished;
    } on _SyncGaveWay {
      // Not a failure: the change this made way for starts another sync. What
      // the last one set aside and this one didn't come to is still aside.
      _syncOwed = true;
      for (final MapEntry(:key, value: reason) in setAsideBefore.entries) {
        final slash = key.indexOf('/');
        if (_pendingLocally(
          key.substring(0, slash),
          key.substring(slash + 1),
        )) {
          _uploadRejected.putIfAbsent(key, () => reason);
        }
      }
      return _SyncOutcome.gaveWay;
    } catch (error) {
      if (account.current) {
        _lastFailedUserId = user;
        if (error is PostgrestException && error.code == 'PT426') {
          _upgradeRequiredUserId = user;
        }
        debugPrint('Sync deferred: $error');
      }
      return _SyncOutcome.failed;
    } finally {
      _activeSync = null;
      _changeWaits = null;
      if (account.current) {
        // Every screen reads its data again on this, so only when there is
        // something new to read: after a set, a sync brings back only the row
        // it sent.
        if (before == null ||
            before.changed(_showsTheSame) ||
            !mapEquals(setAsideBefore, _uploadRejected)) {
          _changes.add(null);
        }
        _statusChanges.add(null);
      }
    }
  }

  /// Whether two versions of a row of [table] show the same everywhere: they
  /// differ at most in whether they were uploaded.
  bool _showsTheSame(String table, Object a, Object b) {
    Map<String, dynamic> row(Object value) => switch (value) {
      final ExerciseDefinition r => _exerciseRow(r),
      final Split r => _splitRow(r),
      // [_blockRow] leaves out a length that isn't due for upload.
      final TrainingBlock r => {
        ..._blockRow(r),
        'planned_week_count': r.plannedWeekCount,
        'planned_week_count_updated_at': _ts(r.plannedWeekCountUpdatedAt),
      },
      final TrainingWeek r => _weekRow(r),
      final WorkoutPlan r => _planRow(r),
      final WorkoutSession r => _sessionRow(r),
      final WorkoutProgress r => _progressRow(r),
      final SplitPreference r => _preferenceRow(r),
      _ => throw StateError('Unknown sync row.'),
    };
    // A plan's or workout's `data` repeats its stamps as text, in this
    // device's time zone until the row has been to the server and back.
    Map<String, dynamic> shown(Object value) => switch (row(value)) {
      {'data': final Map<String, dynamic> data} && final columns => {
        ...columns,
        'data':
            {...data}
              ..remove('updatedAt')
              ..remove('deletedAt'),
      },
      final columns => columns,
    };
    return _same(shown(a), shown(b));
  }

  static String _cursorKey(String table) => switch (table) {
    'workout_plans' => 'plans_last_pulled',
    'workout_sessions' => 'sessions_last_pulled',
    _ => '${table}_last_pulled',
  };

  /// Pulls [table]. With [retryHeld] (the first pass of a sync, and only it)
  /// an incremental pull first retries up to [heldRetryBatch] rows that could
  /// not be applied before; a full pull reads them anyway.
  Future<void> _pull(
    String table,
    _SyncAccount account, {
    required bool full,
    bool retryHeld = false,
    Set<String>? seen,
  }) async {
    final prefs = await _checked(SharedPreferences.getInstance(), account);
    final cursor = prefs.getString(_cursorKey(table));
    String? maxSeq = cursor;
    String? afterId;
    String? afterSequence;
    final idColumn = table == 'split_preferences' ? 'user_id' : 'id';
    // A full pull reads every row, the held ones included.
    if (!full && retryHeld) await _retryHeldRows(table, idColumn, account);
    // The ids a full pull returned: a held row it did not return is gone.
    final returned = <String>{};
    while (true) {
      var query = _db
          .from(table)
          .select(table == 'workout_sessions' ? _sessionColumns : '*')
          .eq('user_id', account.id);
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
      final rows = await _asked(request, account);
      await _applyPage(table, idColumn, await _decoded(table, rows), account, (
        row,
      ) {
        if (full) returned.add('${row[idColumn]}');
        seen?.add('${row[idColumn]}');
        // Past a row that could not be applied too: it is kept by id and
        // fetched again on every sync, so the rest of the table never waits
        // for it.
        maxSeq = _maxSequence(maxSeq, row['server_seq']);
      });
      if (rows.length < _pageSize) break;
      afterId = rows.last[idColumn] as String;
      afterSequence = rows.last['server_seq'] as String;
    }
    if (full) {
      final held = _pullRejected[account.id];
      final prefix = '$table/';
      final before = held?.length ?? 0;
      held?.removeWhere(
        (key, _) =>
            key.startsWith(prefix) &&
            !returned.contains(key.substring(prefix.length)),
      );
      if ((held?.length ?? 0) != before) {
        await _checked(_saveRejected(account.id), account);
      }
    }
    // Never below where it was: a full pull reads rows older than the cursor,
    // and _maxSequence only ever moves forward from it.
    // A full pull reads by id, so a row written while it ran can be passed
    // over (its id was behind the page being read) while a later one is
    // read: the cursor it saves stops at the server's clock from before it
    // started, and the next pull reads everything since. Every row stamped
    // before that clock had committed by then: the clock is read under the
    // account lock every write holds until it commits.
    var reached = maxSeq;
    final clock = _serverClock;
    if (full && clock != null && reached != null) {
      final at = DateTime.tryParse(reached);
      if (at == null || at.isAfter(clock)) {
        reached = _maxSequence(cursor, _sequenceText(clock));
      }
    }
    if (reached != null && reached != cursor) {
      // The next pull starts after these rows, so they reach the disk before
      // the cursor does: a phone that loses power never skips them.
      await _checked(HiveService.flushAllWorkoutData(), account);
      await _checked(prefs.setString(_cursorKey(table), reached), account);
    }
  }

  /// When every workout was last downloaded in full against a server that
  /// stamps `server_seq` in commit order; removed when the server does not.
  static String _orderedFullPullKey(String user) =>
      'sync_full_pull_ordered_$user';

  /// How often every workout is downloaded again in full, where the daily
  /// full pull only compares stamps ([_sweepSessions]).
  @visibleForTesting
  static Duration workoutsFullPullEvery = const Duration(days: 7);

  /// [at] as PostgREST prints a `timestamptz`, with microseconds, so it
  /// compares with `server_seq` values as text as well as in time.
  static String _sequenceText(DateTime at) {
    final utc = at.toUtc();
    final micros = utc.millisecond * 1000 + utc.microsecond;
    return '${utc.toIso8601String().substring(0, 19)}.'
        '${micros.toString().padLeft(6, '0')}+00:00';
  }

  /// The workout columns a pull reads: every one applying a row looks at,
  /// with `data` as text, so the heavy part of a page is decoded off the UI
  /// thread ([_decoded]) rather than while the response is read.
  /// `accepted_at` exists only on a server that judges edit times.
  String get _sessionColumns => [
    'id',
    'user_id',
    'split_id',
    'plan_id',
    'training_week_id',
    'week_number',
    'updated_at',
    'deleted_at',
    'server_seq',
    if (_serverJudgesEditTimes) 'accepted_at',
    'data::text',
  ].join(',');

  /// The columns that say whether this device holds the server's version of
  /// a workout ([_holdsServerSession]).
  static const _sessionStampColumns =
      'id,split_id,plan_id,training_week_id,week_number,updated_at,'
      'accepted_at,deleted_at,server_seq';

  /// [rows] of [table] as a pull applies them: a page of workouts read with
  /// [_sessionColumns] has its `data` decoded, in a background isolate for a
  /// long page, which also builds each workout ([_prebuilt]).
  Future<List<Map<String, dynamic>>> _decoded(
    String table,
    List<Map<String, dynamic>> rows,
  ) async {
    if (table != 'workout_sessions') return rows;
    if (rows.length < isolatePageRows) {
      return [for (final row in rows) _withDecodedData(row)];
    }
    final page = await compute(_decodeSessionPage, rows);
    for (final (row, session) in page) {
      if (session != null) _prebuilt[row] = session;
    }
    return [for (final (row, _) in page) row];
  }

  /// Applies a page of pulled rows in order, calling [each] for every row
  /// first. Workouts are written to Hive [_applyBatch] at a time, and the
  /// rows held or released among them are saved after that write, so a sync
  /// stopped in between leaves the held rows as they were. Nothing else runs
  /// between deciding a batch and writing it.
  Future<void> _applyPage(
    String table,
    String idColumn,
    List<Map<String, dynamic>> rows,
    _SyncAccount account,
    void Function(Map<String, dynamic> row) each,
  ) async {
    if (table != 'workout_sessions') {
      for (final row in rows) {
        account.check();
        each(row);
        await _applyPulled(table, idColumn, row, account);
      }
      return;
    }
    for (var start = 0; start < rows.length; start += _applyBatch) {
      final sessions = <String, WorkoutSession>{};
      final held = <String, String?>{};
      for (final row in rows.skip(start).take(_applyBatch)) {
        account.check();
        each(row);
        await _applyPulled(
          table,
          idColumn,
          row,
          account,
          sessions: sessions,
          deferred: held,
        );
      }
      account.check();
      if (sessions.isNotEmpty) {
        await _checked(HiveService.putSessionsRaw(sessions), account);
      }
      await _commitHeld(account, held);
    }
  }

  /// Records what [_applyPulled] deferred: each row as held with its reason,
  /// or as applied (null).
  Future<void> _commitHeld(
    _SyncAccount account,
    Map<String, String?> outcomes,
  ) async {
    final held = _pullRejected[account.id] ??= {};
    var changed = false;
    for (final MapEntry(:key, :value) in outcomes.entries) {
      if (value == null) {
        if (held.remove(key) != null) changed = true;
      } else if (held[key] != value) {
        held[key] = value;
        changed = true;
      }
    }
    if (changed) await _checked(_saveRejected(account.id), account);
  }

  /// The daily full pull of workouts against a server that stamps
  /// `server_seq` in commit order. Incremental pulls miss nothing there, so
  /// this only repairs this device's own copy: it reads every workout's ids
  /// and stamps, and downloads in full only those this device lacks, holds in
  /// another version, has a change to, or could not apply before. Like a full
  /// pull it forgets a held row the server no longer has. The cursor stays
  /// where the incremental pulls put it.
  Future<void> _sweepSessions(_SyncAccount account) async {
    const table = 'workout_sessions';
    const prefix = '$table/';
    final returned = <String>{};
    final stale = <String>[];
    String? afterId;
    while (true) {
      var query = _db
          .from(table)
          .select(_sessionStampColumns)
          .eq('user_id', account.id);
      if (afterId != null) query = query.gt('id', afterId);
      final rows = await _asked(
        query.order('id', ascending: true).limit(_pageSize),
        account,
      );
      final held = _pullRejected[account.id] ?? const {};
      for (final row in rows) {
        final id = '${row['id']}';
        returned.add(id);
        if (held.containsKey('$prefix$id') ||
            !_holdsServerSession(row, account.id)) {
          stale.add(id);
        }
      }
      if (rows.length < _pageSize) break;
      afterId = rows.last['id'] as String;
    }
    for (var start = 0; start < stale.length; start += _byIdBatch) {
      final ids = stale.sublist(
        start,
        (start + _byIdBatch).clamp(0, stale.length),
      );
      final rows = await _asked(
        _db
            .from(table)
            .select(_sessionColumns)
            .eq('user_id', account.id)
            .inFilter('id', ids),
        account,
      );
      await _applyPage(
        table,
        'id',
        await _decoded(table, rows),
        account,
        (_) {},
      );
    }
    final held = _pullRejected[account.id];
    final before = held?.length ?? 0;
    held?.removeWhere(
      (key, _) =>
          key.startsWith(prefix) &&
          !returned.contains(key.substring(prefix.length)),
    );
    if ((held?.length ?? 0) != before) {
      await _checked(_saveRejected(account.id), account);
    }
  }

  /// Whether this device holds the version of a workout that [stamps] (a row
  /// of [_sessionStampColumns]) describes, with no change of its own.
  bool _holdsServerSession(Map<String, dynamic> stamps, String owner) {
    final local = HiveService.getSessionById(stamps['id'] as String);
    return local != null &&
        local.dirty != true &&
        local.userId == owner &&
        local.splitId == stamps['split_id'] &&
        local.planId == stamps['plan_id'] &&
        local.trainingWeekId == stamps['training_week_id'] &&
        local.weekNumber == stamps['week_number'] &&
        _sameInstant(local.deletedAt, _parseTs(stamps['deleted_at'])) &&
        _sameInstant(local.updatedAt, _editTime(stamps));
  }

  /// Splits the server has never had, once a full pull of splits says so.
  ///
  /// - A split deleted before it ever uploaded has nothing to delete there,
  ///   and its children would upload under a parent the server refuses. Its
  ///   rows are marked synced instead, so nothing of it uploads.
  /// - The `My Split` a sign-in makes while the cache is empty stays only
  ///   while the account has no other split. Once its own splits are here, an
  ///   untouched one that never uploaded leaves the device: it would be an
  ///   extra split, or a sixth the server refuses. Nothing of it is sent.
  Future<void> _settleLocalOnlySplits(
    String user,
    Set<String> serverSplits,
  ) async {
    for (final split in HiveService.getAllSplitsRaw()) {
      if (split.dirty != true ||
          split.deletedAt == null ||
          serverSplits.contains(split.id) ||
          (split.userId != null && split.userId != user)) {
        continue;
      }
      bool under(String? splitId) => splitId == split.id;
      for (final r in HiveService.getAllPlansRaw()) {
        if (under(r.splitId) && r.dirty == true) {
          await HiveService.putPlanRaw(r.copyWith(dirty: false));
        }
      }
      for (final r in HiveService.getAllSessionsRaw()) {
        if (under(r.splitId) && r.dirty == true) {
          await HiveService.putSessionRaw(r.copyWith(dirty: false));
        }
      }
      for (final r in HiveService.getAllTrainingBlocksRaw()) {
        if (under(r.splitId) && r.dirty == true) {
          await HiveService.putTrainingBlockRaw(r.copyWith(dirty: false));
        }
      }
      for (final r in HiveService.getAllTrainingWeeksRaw()) {
        if (under(r.splitId) && r.dirty == true) {
          await HiveService.putTrainingWeekRaw(r.copyWith(dirty: false));
        }
      }
      for (final r in HiveService.getAllWorkoutProgressRaw()) {
        if (under(r.splitId) && r.dirty == true) {
          await HiveService.putWorkoutProgressRaw(r.copyWith(dirty: false));
        }
      }
      await HiveService.putSplitRaw(split.copyWith(dirty: false));
    }

    await _dropUnusedPlaceholder(user, serverSplits);
    // Then a split made here that has the name of one the pull just brought
    // (local-only use adopted beside the account's own, say) is renamed the
    // way the server's refusal of a duplicate name would have it, *My Split
    // (2)*: the cache keeps names unique.
    for (final split in HiveService.getSplits()) {
      if (split.dirty != true || serverSplits.contains(split.id)) continue;
      final others = {
        for (final s in HiveService.getSplits())
          if (s.id != split.id) s.name.toLowerCase(),
      };
      if (!others.contains(split.name.toLowerCase())) continue;
      var index = 2;
      String candidate;
      do {
        final suffix = ' ($index)';
        candidate =
            '${split.name.substring(0, split.name.length.clamp(0, 24 - suffix.length))}$suffix';
        index++;
      } while (others.contains(candidate.toLowerCase()));
      _whole = false;
      await HiveService.putSplitRaw(
        split.copyWith(
          name: candidate,
          updatedAt: SyncClock.now(),
          dirty: true,
        ),
      );
    }
  }

  Future<void> _dropUnusedPlaceholder(
    String user,
    Set<String> serverSplits,
  ) async {
    final placeholder = HiveService.getSplitById(defaultSplitIdForUser(user));
    final others = [
      for (final s in HiveService.getSplits())
        if (s.id != placeholder?.id) s,
    ];
    if (placeholder == null ||
        serverSplits.contains(placeholder.id) ||
        placeholder.updatedAt != null ||
        placeholder.dirty != true ||
        placeholder.deletedAt != null ||
        others.isEmpty ||
        !SplitInstallTarget.isUntouchedDefault(placeholder, user)) {
      return;
    }
    _whole = false;
    final preference = HiveService.getSplitPreference(user);
    if (preference != null && preference.activeSplitId == placeholder.id) {
      await HiveService.putSplitPreferenceRaw(
        SplitPreference(
          userId: user,
          activeSplitId: others.first.id,
          updatedAt: preference.updatedAt,
          dirty: true,
        ),
      );
    }
    await HiveService.removeRowsRaw(
      TrainingBlockGraph(
        ownerId: user,
        splits: [placeholder],
        plans: const [],
        sessions: const [],
        blocks: [
          for (final r in HiveService.getAllTrainingBlocksRaw())
            if (r.splitId == placeholder.id) r,
        ],
        weeks: [
          for (final r in HiveService.getAllTrainingWeeksRaw())
            if (r.splitId == placeholder.id) r,
        ],
        progress: [
          for (final r in HiveService.getAllWorkoutProgressRaw())
            if (r.splitId == placeholder.id) r,
        ],
      ),
    );
  }

  /// Applies one pulled row and keeps [_pullRejected] in step with it: a row
  /// that cannot be applied is remembered with its reason, and one that
  /// applies is forgotten, wherever it failed before.
  /// [requeue] moves a row that still fails to the back of the queue, so the
  /// next retry starts with ones not tried yet. Without [save] the caller
  /// saves the held rows itself; returns whether they changed.
  /// With [sessions] a workout is collected there instead of written, and
  /// with [deferred] the outcome is recorded there for [_commitHeld] instead
  /// of in the held rows.
  Future<bool> _applyPulled(
    String table,
    String idColumn,
    Map<String, dynamic> row,
    _SyncAccount account, {
    bool requeue = false,
    bool save = true,
    Map<String, WorkoutSession>? sessions,
    Map<String, String?>? deferred,
  }) async {
    final key = '$table/${row[idColumn]}';
    // Anything about the row itself, including a value of the wrong type
    // (TypeError, ArgumentError) or a state its helpers refuse (StateError),
    // holds this row only. An account change has its own type and still
    // stops the sync, as do the network and local storage.
    final reason = await _rejection(
      () => _checked(
        _applyRow(table, row, account.id, sessions: sessions),
        account,
      ),
      anyRowError: true,
    );
    if (deferred != null) {
      deferred[key] = reason;
      return false;
    }
    final held = _pullRejected[account.id] ??= {};
    var changed = false;
    if (reason == null) {
      changed = held.remove(key) != null;
    } else {
      changed = held[key] != reason || requeue;
      if (requeue) held.remove(key);
      held[key] = reason;
    }
    if (changed && save) await _checked(_saveRejected(account.id), account);
    return changed;
  }

  /// How many held rows of one table a sync fetches again by id.
  @visibleForTesting
  static int heldRetryBatch = 100;

  /// Fetches up to [heldRetryBatch] rows of [table] that could not be applied
  /// before, by id, oldest first, and tries them again. One that still fails
  /// goes to the back, so every held row comes round; one the server no
  /// longer returns is forgotten. A sync runs this once per table.
  Future<void> _retryHeldRows(
    String table,
    String idColumn,
    _SyncAccount account,
  ) async {
    final held = _pullRejected[account.id];
    final prefix = '$table/';
    final batch =
        [
          for (final key in held?.keys ?? const <String>[])
            if (key.startsWith(prefix)) key.substring(prefix.length),
        ].take(heldRetryBatch).toList();
    if (batch.isEmpty) return;
    var query = _db.from(table).select().eq('user_id', account.id);
    if (idColumn != 'user_id') query = query.inFilter(idColumn, batch);
    final rows = await _asked(query, account);
    final found = {for (final row in rows) '${row[idColumn]}'};
    var changed = false;
    if (batch.any((id) => !found.contains(id))) {
      held!.removeWhere(
        (key, _) =>
            key.startsWith(prefix) &&
            batch.contains(key.substring(prefix.length)) &&
            !found.contains(key.substring(prefix.length)),
      );
      changed = true;
    }
    // Reordered in memory row by row, saved once.
    for (final row in rows) {
      account.check();
      if (await _applyPulled(
        table,
        idColumn,
        row,
        account,
        requeue: true,
        save: false,
      )) {
        changed = true;
      }
    }
    if (changed) await _checked(_saveRejected(account.id), account);
  }

  /// Runs [step] for one row and returns null, or the reason the row was
  /// rejected: validation here, a server error that concerns that row only,
  /// or a row this app cannot read. Anything else (the network, the account,
  /// an update being required) is rethrown and stops the whole sync.
  ///
  /// [anyRowError] also counts the errors a malformed row throws on the way
  /// in (a cast, an argument, a refused state). Only applying a pulled row
  /// asks for that; an upload of this device's own data that throws one is a
  /// bug to surface, not a row to hide.
  Future<String?> _rejection(
    Future<void> Function() step, {
    bool anyRowError = false,
  }) async {
    try {
      await step();
      return null;
    } on _SyncAccountChanged {
      rethrow;
    } on SyncRowRejected catch (error) {
      return error.message;
    } on FormatException catch (error) {
      return error.message;
    } on PostgrestException catch (error) {
      if (!rejectsOnlyThisRow(error)) rethrow;
      return '${error.code}: ${error.message}';
    } on TypeError catch (error) {
      if (!anyRowError) rethrow;
      return 'Unreadable row: $error';
    } on ArgumentError catch (error) {
      if (!anyRowError) rethrow;
      return 'Unreadable row: ${error.message}';
    } on StateError catch (error) {
      if (!anyRowError) rethrow;
      return error.message;
    }
  }

  /// Uploads one row. When it is rejected it is set aside (it stays pending
  /// here) and false is returned, so the sync carries on with the rest.
  Future<bool> _unlessRejected(
    String table,
    String id,
    Future<void> Function() step,
  ) async {
    final reason = await _rejection(step);
    if (reason == null) return true;
    _uploadRejected['$table/$id'] = reason;
    return false;
  }

  /// The parent of [row] whose own upload this sync set aside, if any. Only
  /// uploads count: a parent pulled from the server that could not be applied
  /// here says nothing about whether this device's copy of it is fine.
  String? _setAsideParent(Map<String, dynamic> row) {
    for (final (table, column) in const [
      ('splits', 'split_id'),
      ('training_blocks', 'block_id'),
      ('workout_plans', 'plan_id'),
      ('training_weeks', 'training_week_id'),
      ('training_weeks', 'active_week_id'),
    ]) {
      final key = '$table/${row[column]}';
      if (row[column] != null && _uploadRejected.containsKey(key)) return key;
    }
    return null;
  }

  static Map<String, String> _decodeRejected(String? stored) {
    if (stored == null) return {};
    try {
      return Map<String, String>.from(jsonDecode(stored) as Map);
    } on Object {
      return {};
    }
  }

  Future<void> _saveRejected(String user) async {
    final prefs = await SharedPreferences.getInstance();
    final held = _pullRejected[user] ?? const {};
    if (held.isEmpty) {
      await prefs.remove(_pullRejectedKey(user));
    } else {
      await prefs.setString(_pullRejectedKey(user), jsonEncode(held));
    }
  }

  static Map<String, ({int? count, DateTime? clock})> _decodeLengths(
    String? stored,
  ) {
    if (stored == null) return {};
    try {
      return {
        for (final MapEntry(:key, :value)
            in (jsonDecode(stored) as Map).entries)
          key as String: (
            count: (value as Map)['count'] as int?,
            clock:
                value['clock'] == null
                    ? null
                    : DateTime.parse(value['clock'] as String).toUtc(),
          ),
      };
    } on Object {
      return {};
    }
  }

  /// Records [row] as the server's current length of its block.
  Future<void> _sawLength(String owner, Map<String, dynamic> row) async {
    final seen = _seenLengths[owner] ??= {};
    final id = row['id'] as String;
    final value = (
      count: row['planned_week_count'] as int?,
      clock: _parseTs(row['planned_week_count_updated_at']),
    );
    final before = seen[id];
    if (before != null &&
        before.count == value.count &&
        _sameInstant(before.clock, value.clock)) {
      return;
    }
    seen[id] = value;
    await (await SharedPreferences.getInstance()).setString(
      _seenLengthsKey(owner),
      jsonEncode({
        for (final MapEntry(:key, :value) in seen.entries)
          key: {
            'count': value.count,
            'clock': value.clock?.toUtc().toIso8601String(),
          },
      }),
    );
  }

  /// Whether [block]'s length differs from the server's as this device last
  /// saw it. Null when the server has never sent this device the block: a
  /// block an older app synced, or one the server does not have yet.
  bool? _lengthChangedSinceSeen(TrainingBlock block) {
    final seen =
        block.userId == null ? null : _seenLengths[block.userId!]?[block.id];
    if (seen == null) return null;
    return seen.count != block.plannedWeekCount ||
        !_sameInstant(seen.clock, block.plannedWeekCountUpdatedAt);
  }

  /// Whether this device sends [block]'s length: when it changed here since
  /// the server's was last seen, or when the server has never sent the block
  /// (every pull records the blocks the server has, so after one this means
  /// the server does not have it yet).
  bool _lengthChangedHere(TrainingBlock block) =>
      _lengthChangedSinceSeen(block) ?? true;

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

  /// An error about the request rather than any row in it: the account must
  /// update (PT426), the session or its token (PGRST3xx, 28xxx, 401, 403),
  /// the schema (PGRST204, class 42 but an ownership check, 3D, 3F), or the
  /// server or the connection to the database (PGRST0xx, 08, 53, 57P, 58,
  /// XX, or an HTTP 5xx with no PostgREST code). Splitting a batch that
  /// failed this way would fail every part the same way.
  @visibleForTesting
  static bool failsWholeRequest(PostgrestException error) {
    final code = error.code;
    if (code == null || code.isEmpty) return true;
    if (RegExp(r'^\d{3}$').hasMatch(code)) {
      return code == '401' || code == '403' || code.startsWith('5');
    }
    return code == 'PT426' ||
        code.startsWith('PGRST0') ||
        code.startsWith('PGRST3') ||
        code == 'PGRST204' ||
        (code.startsWith('42') && code != '42501') ||
        const [
          '08',
          '28',
          '3D',
          '3F',
          '53',
          '57P',
          '58',
          'XX',
        ].any(code.startsWith);
  }

  /// Asks the server for its clock and corrects [SyncClock] by it. Only an
  /// answer that the function does not exist (a server before 20261203130000,
  /// which judges conflicts by the raw stamps) turns judging off; any other
  /// failure stops this sync like every other request, so a passing outage
  /// cannot make this device compare raw stamps.
  Future<void> _measureServerClock(_SyncAccount account) async {
    _serverClock = null;
    final sentAt = SyncClock.deviceNow();
    Object? value;
    try {
      value = await _asked(
        _db.rpc<dynamic>('sync_clock', params: const {}, get: true),
        account,
      );
    } on PostgrestException catch (error) {
      if (error.code != 'PGRST202' && error.code != '404') rethrow;
      await _checked(_rememberJudges(false), account);
      return;
    }
    final receivedAt = SyncClock.deviceNow();
    final server = value is String ? DateTime.tryParse(value) : null;
    await _checked(_rememberJudges(server != null), account);
    if (server == null) return;
    _serverClock = server.toUtc();
    await _checked(
      SyncClock.observe(server: server, sentAt: sentAt, receivedAt: receivedAt),
      account,
    );
  }

  Future<void> _rememberJudges(bool judges) async {
    if (judges == _serverJudgesEditTimes) return;
    _serverJudgesEditTimes = judges;
    await (await SharedPreferences.getInstance()).setBool(_judgesKey, judges);
  }

  /// When the edit in [row] was made, as the server judges it: the stamp its
  /// writer sent, but never later than when the server accepted it
  /// ([accepted], or `server_seq` on a row stored before that column). A
  /// phone whose clock runs fast cannot make an edit look newer than it is.
  DateTime? _editTime(
    Map<String, dynamic> row, {
    String column = 'updated_at',
    String accepted = 'accepted_at',
  }) {
    final stamp = _parseTs(row[column]);
    if (!_serverJudgesEditTimes || stamp == null) return stamp;
    DateTime? at(Object? value) =>
        value is String ? DateTime.tryParse(value)?.toUtc() : null;
    final stored = at(row[accepted]) ?? at(row['server_seq']);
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

  /// Uploads [uploads], this device's changes to [table], in as few requests
  /// as [uploadBatchRows] and [uploadBatchBytes] allow, with each row treated
  /// as it is on its own ([_push]). A row that fails the checks here is set
  /// aside without a request. The server refuses a batch as a whole when one
  /// row is refused (one statement), and stores none of it, so a refused
  /// batch is halved until each part goes through or a row is alone; alone,
  /// it goes through its own upload, which sets it aside or resolves it
  /// exactly as before, and everything else uploads. Only an error about the
  /// request itself ([failsWholeRequest]: the network, the account, an update
  /// being required) stops the sync without halving.
  Future<void> _uploadTable(
    String table,
    List<_Upload> uploads,
    _SyncAccount account,
  ) async {
    final groups = <String, List<_Upload>>{};
    for (final upload in uploads) {
      final reason = await _rejection(
        () async => _checkUpload(table, upload.row, account),
      );
      if (reason != null) {
        _uploadRejected['$table/${upload.id}'] = reason;
        continue;
      }
      if (_isBootstrap(table, upload.id) && upload.row['deleted_at'] == null) {
        _giveWay();
        // Inserted only when absent, which takes a request of its own.
        await _unlessRejected(table, upload.id, upload.step);
        continue;
      }
      // A batch is sent with the union of its rows' columns, a missing one
      // as null. A block that leaves its length out (to keep the server's)
      // must not share a batch with one that sends it.
      final columns = (upload.row.keys.toList()..sort()).join(',');
      groups.putIfAbsent(columns, () => []).add(upload);
    }
    for (final group in groups.values) {
      var start = 0;
      while (start < group.length) {
        var end = start;
        var bytes = 0;
        while (end < group.length && end - start < uploadBatchRows) {
          final size = utf8.encode(jsonEncode(group[end].row)).length;
          if (end > start && bytes + size > uploadBatchBytes) break;
          bytes += size;
          end++;
        }
        await _uploadBatch(table, group.sublist(start, end), account);
        start = end;
      }
    }
  }

  /// Sends one batch of [_uploadTable] and applies what the server answered
  /// for each row, matched by id.
  Future<void> _uploadBatch(
    String table,
    List<_Upload> batch,
    _SyncAccount account,
  ) async {
    _giveWay();
    if (batch.length == 1) {
      await _unlessRejected(table, batch.single.id, batch.single.step);
      return;
    }
    final List<Map<String, dynamic>> rows;
    try {
      account.check();
      rows = await _checked(
        _db.from(table).upsert([for (final u in batch) u.row]).select(),
        account,
      );
    } on PostgrestException catch (error) {
      // A batch can fail where its rows alone would not (two of them
      // touching one row through a trigger, 21000; a statement timeout,
      // 57014), so it is split unless the error is about the request
      // itself. Alone, a row decides as it always has: a real outage still
      // stops the sync there.
      if (failsWholeRequest(error)) rethrow;
      final half = batch.length ~/ 2;
      await _uploadBatch(table, batch.sublist(0, half), account);
      await _uploadBatch(table, batch.sublist(half), account);
      return;
    }
    final idColumn = table == 'split_preferences' ? 'user_id' : 'id';
    final stored = {for (final row in rows) '${row[idColumn]}': row};
    final clean = <String, Map<String, dynamic>>{};
    for (final upload in batch) {
      final acknowledged = stored[upload.id];
      if (acknowledged == null) {
        // Sent again on its own, which sets it aside if the server still
        // does not acknowledge it.
        await _unlessRejected(table, upload.id, upload.step);
        continue;
      }
      final reason = await _rejection(
        () => _acknowledge(
          table,
          upload.id,
          upload.row,
          acknowledged,
          account,
          clean: clean,
        ),
      );
      if (reason != null) _uploadRejected['$table/${upload.id}'] = reason;
    }
    await _checked(_markCleanBatch(table, clean), account);
  }

  /// What [_push] checks before it sends [row]. Throws [SyncRowRejected] for
  /// a row that waits here without a request.
  void _checkUpload(
    String table,
    Map<String, dynamic> row,
    _SyncAccount account,
  ) {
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
  }

  Future<void> _push(
    String table,
    Map<String, dynamic> row,
    _SyncAccount account,
  ) async {
    _checkUpload(table, row, account);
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
    await _acknowledge(table, id, row, rows.single, account);
  }

  /// Applies the server's answer to this device's upload of [row].
  /// With [clean], a row the server stored as sent is collected there and
  /// marked synced with the rest of its batch ([_markCleanBatch]).
  Future<void> _acknowledge(
    String table,
    String id,
    Map<String, dynamic> row,
    Map<String, dynamic> acknowledged,
    _SyncAccount account, {
    Map<String, Map<String, dynamic>>? clean,
  }) async {
    final matches = _rowMatches(row, acknowledged);
    if (clean != null && matches && table != 'training_blocks') {
      // Checked against this device's copy when the batch is marked, which
      // is later and so no less strict than checking it now.
      clean[id] = row;
      return;
    }
    // Read before the length record below, which _blockRow consults.
    final latest = _localRow(table, id);
    if (table == 'training_blocks' && row.containsKey('planned_week_count')) {
      // The server now has this device's length (or kept a newer one, which
      // the acknowledged row below brings here). Recorded before anything
      // else: it is the server's length even if the block changed here while
      // the upload was in flight, and that change must then count as made
      // here rather than lose to this device's own earlier upload.
      await _checked(_sawLength(account.id, acknowledged), account);
    }
    if (latest == null || !_same(latest, row)) return;
    if (!matches) {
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

  /// Marks synced the rows of one batch that the server stored as [sent],
  /// unless they changed here since. Each row is checked and marked with
  /// nothing in between, as [_markClean] does; workouts are written to Hive
  /// in one batch.
  Future<void> _markCleanBatch(
    String table,
    Map<String, Map<String, dynamic>> sent,
  ) async {
    if (table == 'workout_sessions') {
      final clean = <String, WorkoutSession>{};
      for (final MapEntry(:key, :value) in sent.entries) {
        final local = HiveService.getSessionById(key);
        if (local == null || !_same(_sessionRow(local), value)) continue;
        local.dirty = false;
        clean[key] = local;
      }
      if (clean.isNotEmpty) await HiveService.putSessionsRaw(clean);
      return;
    }
    // The catalog is read once for the batch, not once per row.
    final definitions =
        table == 'exercise_definitions'
            ? {for (final d in ExerciseCatalog.stored) d.id: d}
            : null;
    for (final MapEntry(:key, :value) in sent.entries) {
      final latest =
          definitions == null
              ? _localRow(table, key)
              : switch (definitions[key]) {
                final d? => _exerciseRow(d),
                null => null,
              };
      if (latest == null || !_same(latest, value)) continue;
      await _markClean(table, key);
    }
  }

  Future<void> _pushSplit(Split split, _SyncAccount account) async {
    for (var attempt = 0; attempt <= 5; attempt++) {
      try {
        await _push('splits', _splitRow(split), account);
        return;
      } on PostgrestException catch (error) {
        final capacity =
            (error.code == '23514' || error.code == 'P0001') &&
            isSplitLimitRefusal(error.message);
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
        // Another device made this week too. The week, its rival and the
        // workouts under them change together.
        _whole = false;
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
    if (row['id'] case final String id when !TrainingRowRules.storableId(id)) {
      throw SyncRowRejected('The ID is too long to store.');
    }
    if (table == 'exercise_definitions') {
      final value = ExerciseDefinition.fromJson({
        ...Map<String, dynamic>.from(row['data'] as Map),
        'id': row['id'],
        'userId': owner,
      });
      if (!TrainingRowRules.exerciseOrigin(value.id, builtIn: value.builtIn)) {
        throw SyncRowRejected('Invalid exercise ID.');
      }
      return;
    }
    if (table == 'splits') {
      if (!TrainingRowRules.splitName(row['name'] as String)) {
        throw SyncRowRejected('Invalid split name.');
      }
      return;
    }
    if (table == 'workout_plans' || table == 'workout_sessions') {
      final exercises = (row['data'] as Map)['exercises'] as List?;
      for (final exercise in exercises ?? const []) {
        final id = (exercise as Map)['exerciseId'];
        if (id is String && !TrainingRowRules.storableId(id)) {
          throw SyncRowRejected('An exercise ID is too long to store.');
        }
      }
    }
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
    if (table == 'training_blocks') {
      if (!TrainingRowRules.blockName(row['name'] as String)) {
        throw SyncRowRejected('Invalid block name.');
      }
      final weeks = row['planned_week_count'];
      // A deletion goes through whatever the length: it is the way to be rid
      // of a block that is too long.
      if (weeks is! int? ||
          (weeks != null && weeks < 1) ||
          (row['deleted_at'] == null && !TrainingRowRules.blockLength(weeks))) {
        throw SyncRowRejected('Invalid intended block length.');
      }
    }
    if (table == 'training_weeks' &&
        row['deleted_at'] == null &&
        !TrainingRowRules.weekNumber(row['number'] as int)) {
      throw SyncRowRejected('Invalid week number.');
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
  /// uploads with. A row that comes out different here leaves the device's
  /// rows no longer [_whole].
  Future<void> _applyRow(
    String table,
    Map<String, dynamic> row,
    String owner, {
    bool acknowledged = false,
    Map<String, WorkoutSession>? sessions,
  }) async {
    final id = (row['id'] ?? row['user_id']) as String;
    final before = _whole ? _heldRow(table, id) : null;
    try {
      await _storeRow(
        table,
        row,
        owner,
        acknowledged: acknowledged,
        sessions: sessions,
      );
    } finally {
      if (_whole) {
        final now = sessions?[id] ?? _heldRow(table, id);
        _whole =
            identical(before, now) ||
            (before != null &&
                now != null &&
                ++_rowsCompared <= _HeldRows._mostCompared &&
                _showsTheSame(table, before, now));
      }
    }
  }

  /// This device's copy of a row, deleted ones included.
  Object? _heldRow(String table, String id) => switch (table) {
    'exercise_definitions' =>
      ExerciseCatalog.stored.where((d) => d.id == id).firstOrNull,
    'splits' => HiveService.getSplitById(id),
    'training_blocks' => HiveService.getTrainingBlockById(id),
    'training_weeks' => HiveService.getTrainingWeekById(id),
    'workout_plans' => HiveService.getPlanById(id),
    'workout_sessions' => HiveService.getSessionById(id),
    'workout_progress' => HiveService.getWorkoutProgressById(id),
    'split_preferences' => HiveService.getSplitPreference(id),
    _ => throw StateError('Unknown sync row.'),
  };

  Future<void> _storeRow(
    String table,
    Map<String, dynamic> row,
    String owner, {
    required bool acknowledged,
    Map<String, WorkoutSession>? sessions,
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
    final remoteTime = _editTime(row);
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
    // A block's length resolves on its own clock rather than by the row's
    // last-write-wins: a rename must not undo an extension, nor an extension a
    // rename. Only a block whose length was changed here and not uploaded yet
    // weighs its length against the server's; every other block takes the
    // server's length and clock as they are, because the server has resolved
    // every length change since. A stale clock (a fast phone's, kept by an
    // older app) therefore never wins here or gets uploaded again. Against a
    // server below schema 4 there is no clock, so a tie keeps the larger count:
    // the count only grows, as it always has.
    final clockAware = _schemaFor(owner) >= 4;
    ({int? count, DateTime? clock})? length;
    var uploadLength = false;
    if (table == 'training_blocks' && row['deleted_at'] == null) {
      final remoteCount = row['planned_week_count'] as int?;
      final remoteClock =
          clockAware ? _parseTs(row['planned_week_count_updated_at']) : null;
      length = (count: remoteCount, clock: remoteClock);
      final block = HiveService.getTrainingBlockById(id);
      // A server without a length (a row a pre-length writer created) never
      // replaces one, as the server's own rule says.
      if (!acknowledged &&
          block != null &&
          block.userId == owner &&
          block.splitId == row['split_id'] &&
          block.deletedAt == null &&
          // Without a record the server's length wins: a block an older app
          // synced cannot tell a pending length change from a stale stamp.
          ((block.dirty == true && _lengthChangedSinceSeen(block) == true) ||
              (remoteCount == null && block.plannedWeekCount != null))) {
        final localCount =
            block.plannedWeekCount ??
            HiveService.weeksForBlock(row['split_id'] as String, id).fold<int>(
              1,
              (highest, w) => w.number > highest ? w.number : highest,
            );
        final localClock = clockAware ? block.plannedWeekCountUpdatedAt : null;
        // Each side's clock as the server judges it; the stamps kept are the
        // ones written, so an upload echoes the server's clock on a tie.
        final now = SyncClock.now();
        final judgedLocal =
            localClock != null && localClock.isAfter(now) ? now : localClock;
        final judgedRemote =
            clockAware
                ? _editTime(
                  row,
                  column: 'planned_week_count_updated_at',
                  accepted: 'planned_week_count_accepted_at',
                )
                : null;
        // The newer clock wins; a tie (every pre-4 writer) keeps the larger
        // count, as mergeBlockDuration and the server do.
        final order =
            remoteCount == null
                ? 1
                : judgedLocal == null
                ? (judgedRemote == null ? 0 : -1)
                : judgedRemote == null
                ? 1
                : judgedLocal.compareTo(judgedRemote);
        length =
            order > 0
                ? (count: localCount, clock: localClock)
                : order < 0
                ? (count: remoteCount, clock: remoteClock)
                : (
                  count: localCount > remoteCount! ? localCount : remoteCount,
                  clock: remoteClock,
                );
        uploadLength =
            length.count != remoteCount ||
            !_sameInstant(length.clock, remoteClock);
      }
      await _sawLength(owner, row);
      if (!wins &&
          block != null &&
          (block.plannedWeekCount != length.count ||
              !_sameInstant(block.plannedWeekCountUpdatedAt, length.clock))) {
        // This device's own edit to the row stays pending; only its length
        // follows the outcome above.
        await HiveService.putTrainingBlockRaw(
          block.copyWith(
            plannedWeekCount: length.count,
            plannedWeekCountUpdatedAt: length.clock,
          ),
        );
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
        await HiveService.putTrainingBlockRaw(
          TrainingBlock(
            id: id,
            splitId: row['split_id'] as String,
            name: row['name'] as String,
            plannedWeekCount:
                length?.count ?? row['planned_week_count'] as int?,
            plannedWeekCountUpdatedAt:
                length != null
                    ? length.clock
                    : (clockAware
                        ? _parseTs(row['planned_week_count_updated_at'])
                        : null),
            position: row['position'] as int,
            createdAt: _parseTs(row['created_at'])!,
            updatedAt:
                uploadLength && remoteTime == null
                    ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
                    : remoteTime,
            deletedAt: _parseTs(row['deleted_at']),
            userId: owner,
            // A length changed here that the server does not have yet still
            // has to be uploaded.
            dirty: uploadLength,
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
        final value = _prebuilt[row] ?? _sessionFromRow(row);
        value.userId = owner;
        value.updatedAt = remoteTime;
        value.deletedAt = _parseTs(row['deleted_at']);
        value.dirty = false;
        if (sessions != null) {
          sessions[id] = value;
        } else {
          await HiveService.putSessionRaw(value);
        }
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
    bool leaves(String? splitId, DateTime? deletedAt) {
      if (splitId != split.id || deletedAt != null) return false;
      _whole = false;
      return true;
    }

    for (final b in HiveService.getAllTrainingBlocksRaw().where(
      (r) => leaves(r.splitId, r.deletedAt),
    )) {
      await HiveService.putTrainingBlockRaw(
        b.copyWith(deletedAt: deleted, dirty: true),
      );
    }
    for (final w in HiveService.getAllTrainingWeeksRaw().where(
      (r) => leaves(r.splitId, r.deletedAt),
    )) {
      await HiveService.putTrainingWeekRaw(
        w.copyWith(deletedAt: deleted, dirty: true),
      );
    }
    for (final p in HiveService.getAllWorkoutProgressRaw().where(
      (r) => leaves(r.splitId, r.deletedAt),
    )) {
      await HiveService.putWorkoutProgressRaw(
        p.copyWith(deletedAt: deleted, dirty: true),
      );
    }
    for (final p in HiveService.getAllPlansRaw().where(
      (r) => leaves(r.splitId, r.deletedAt),
    )) {
      await HiveService.putPlanRaw(p.copyWith(deletedAt: deleted, dirty: true));
    }
    for (final session in HiveService.getAllSessionsRaw().where(
      (r) => leaves(r.splitId, r.deletedAt),
    )) {
      await HiveService.putSessionRaw(
        session.copyWith(deletedAt: deleted, dirty: true),
      );
    }
  }

  /// The workout in a pulled row, its links taken from the row's columns.
  static WorkoutSession _sessionFromRow(Map<String, dynamic> row) =>
      WorkoutSession.fromJson(
        _canonicalData(row, const [
          'id',
          'splitId',
          'planId',
          'trainingWeekId',
        ]),
      );

  static Map<String, dynamic> _canonicalData(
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

  /// A block's length is sent only when it was changed here
  /// ([_lengthChangedHere]). Otherwise it is the server's, and leaving it out
  /// keeps the stored length and clock: an upload of a rename can neither undo
  /// a newer length set elsewhere nor revive a stale clock.
  Map<String, dynamic> _blockRow(TrainingBlock r) {
    final length = _lengthChangedHere(r);
    return {
      'id': r.id,
      'user_id': r.userId,
      'split_id': r.splitId,
      'name': r.name,
      'position': r.position,
      if (length) 'planned_week_count': r.plannedWeekCount,
      // An older server has no such column, so sending it fails every block
      // upsert. It is sent only once schema 4 was negotiated for the owner.
      if (length && _schemaFor(r.userId) >= 4)
        'planned_week_count_updated_at':
            r.plannedWeekCountUpdatedAt == null
                ? null
                : _ts(r.plannedWeekCountUpdatedAt),
      'created_at': _ts(r.createdAt),
      'updated_at': _ts(r.updatedAt),
      'deleted_at': r.deletedAt == null ? null : _ts(r.deletedAt),
    };
  }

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

/// The rows this device holds, noted at one moment, to tell afterwards whether
/// a sync changed anything a screen could show.
class _HeldRows {
  _HeldRows._(this._tables);

  final Map<String, Map<String, _HeldRow>> _tables;

  /// Rows replaced by another object are compared by content, up to this many.
  /// More, as after a full download, simply count as changed.
  static const _mostCompared = 100;

  static _HeldRows now() => _HeldRows._({
    'exercise_definitions': {
      for (final r in ExerciseCatalog.stored)
        r.id: _HeldRow(r, r.updatedAt, r.dirty),
    },
    'splits': {
      for (final r in HiveService.getAllSplitsRaw())
        r.id: _HeldRow(r, r.updatedAt, r.dirty, r.deletedAt),
    },
    'training_blocks': {
      for (final r in HiveService.getAllTrainingBlocksRaw())
        r.id: _HeldRow(r, r.updatedAt, r.dirty, r.deletedAt),
    },
    'training_weeks': {
      for (final r in HiveService.getAllTrainingWeeksRaw())
        r.id: _HeldRow(r, r.updatedAt, r.dirty, r.deletedAt),
    },
    'workout_plans': {
      for (final r in HiveService.getAllPlansRaw())
        '${r.id}': _HeldRow(r, r.updatedAt, r.dirty, r.deletedAt, r.splitId),
    },
    'workout_sessions': {
      for (final r in HiveService.getAllSessionsRaw())
        '${r.id}': _HeldRow(r, r.updatedAt, r.dirty, r.deletedAt, r.splitId),
    },
    'workout_progress': {
      for (final r in HiveService.getAllWorkoutProgressRaw())
        r.id: _HeldRow(r, r.updatedAt, r.dirty, r.deletedAt),
    },
    'split_preferences': {
      for (final r in HiveService.getAllSplitPreferencesRaw())
        r.userId: _HeldRow(r, r.updatedAt, r.dirty),
    },
  });

  /// Whether any row was added, removed or changed since. Marking one as
  /// uploaded is no change. [same] compares two versions of a row.
  bool changed(bool Function(String table, Object before, Object now) same) {
    final _HeldRows now;
    try {
      now = _HeldRows.now();
    } catch (_) {
      // Storage closed, or a row that can't be read: nothing can be ruled out.
      return true;
    }
    var compared = 0;
    for (final MapEntry(key: table, value: rows) in now._tables.entries) {
      final before = _tables[table]!;
      if (rows.length != before.length) return true;
      for (final MapEntry(key: id, value: row) in rows.entries) {
        final was = before[id];
        if (was == null || row.editedSince(was)) return true;
        if (identical(row.value, was.value)) continue;
        if (++compared > _mostCompared) return true;
        if (!same(table, was.value, row.value)) return true;
      }
    }
    return false;
  }
}

/// One row as it was. Its marks are copied, because some writers edit the
/// stored object itself; those always stamp it, delete it, move it to another
/// split or mark it to upload.
class _HeldRow {
  _HeldRow(
    this.value,
    this.updatedAt,
    bool? dirty, [
    this.deletedAt,
    this.splitId,
  ]) : dirty = dirty == true;

  final Object value;
  final DateTime? updatedAt;
  final bool dirty;
  final DateTime? deletedAt;
  final String? splitId;

  bool editedSince(_HeldRow was) =>
      (dirty && !was.dirty) ||
      splitId != was.splitId ||
      !SyncService._sameInstant(updatedAt, was.updatedAt) ||
      !SyncService._sameInstant(deletedAt, was.deletedAt);
}

/// One of this device's changes waiting to upload: its row, and [step], its
/// upload on its own, which a batch falls back to for this row.
class _Upload {
  const _Upload(this.id, this.row, this.step);

  /// A row whose own upload is [SyncService._push].
  factory _Upload.of(
    String table,
    Map<String, dynamic> row,
    Future<void> Function(String table, Map<String, dynamic> row) push,
  ) => _Upload('${row['id'] ?? row['user_id']}', row, () => push(table, row));

  final String id;
  final Map<String, dynamic> row;
  final Future<void> Function() step;
}

/// A pulled workout row with its `data`, read as text, decoded. A value that
/// does not decode is left as it is, and applying the row fails on it as it
/// would have failed on any malformed row.
Map<String, dynamic> _withDecodedData(Map<String, dynamic> raw) {
  final data = raw['data'];
  if (data is! String) return raw;
  final row = Map<String, dynamic>.from(raw);
  try {
    row['data'] = jsonDecode(data);
  } on FormatException {
    // Left as text; see above.
  }
  return row;
}

/// Runs in a background isolate: decodes a page of pulled workout rows and
/// builds the workout each holds. A row that does not make a workout has
/// none, so applying it meets the same failure on the UI isolate and is
/// handled there as before.
List<(Map<String, dynamic>, WorkoutSession?)> _decodeSessionPage(
  List<Map<String, dynamic>> rows,
) => [
  for (final raw in rows)
    () {
      final row = _withDecodedData(raw);
      try {
        return (row, SyncService._sessionFromRow(row));
      } on Object {
        return (row, null);
      }
    }(),
];
