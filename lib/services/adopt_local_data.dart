import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/split_preference.dart';
import 'account_set_aside.dart';
import 'coach/coach_key_store.dart';
import 'coach/coach_memory.dart';
import 'exercise_catalog.dart';
import 'exercise_name_adoption.dart';
import 'hive_service.dart';
import 'local_only_mode.dart';
import 'recovery_ledger.dart';
import 'supabase_service.dart';
import 'sync_service.dart';
import 'training_block_graph.dart';
import 'training_block_migration.dart';
import 'training_block_restore.dart';

/// Thrown by a preparation that would add work made without an account to the
/// account now signed in, before anything is added: the person is asked first
/// (`AddLocalDataScreen`), and [AdoptLocalData.prepareLocal] runs again with
/// their answer.
class LocalDataNeedsConsent implements Exception {
  const LocalDataNeedsConsent({
    required this.userId,
    required this.plans,
    required this.workouts,
  });

  /// The account that would get the data.
  final String userId;
  final int plans;
  final int workouts;
}

/// Who the on-device cache belongs to, and handing it from one owner to the
/// next.
///
/// The cache holds one owner at a time: the account in
/// [RecoveryLedger.cacheOwner], or nobody (local-only use, or data from
/// before accounts). An account that signs in adopts unowned data once the
/// person has said so, and [OwnerStep.adopted] records that it has here. When
/// another account, or local-only use, takes the device, whatever the previous
/// account had not synced is set aside for it ([AccountSetAside]) and comes
/// back only when that account signs in here again; the rest of its cache
/// leaves the device.
class AdoptLocalData {
  AdoptLocalData._();

  /// The pull cursors. They track only the cache owner's rows.
  static const _pullCursorKeys = [
    'exercise_definitions_last_pulled',
    'splits_last_pulled',
    'split_preferences_last_pulled',
    'plans_last_pulled',
    'sessions_last_pulled',
    'training_blocks_last_pulled',
    'training_weeks_last_pulled',
    'workout_progress_last_pulled',
  ];

  static String? _preparedUserId;
  static String? _preparingUserId;
  static Future<void>? _preparation;
  static String? _syncingUserId;
  static Future<void>? _backgroundSync;

  /// Runs in a handover between setting rows aside and removing them, where
  /// a save from a closing screen can land. Tests only.
  @visibleForTesting
  static Future<void> Function()? debugAfterSetAside;

  /// As a relaunch does: the next preparation runs in full. Tests only.
  @visibleForTesting
  static void debugForgetPreparation() => _preparedUserId = null;

  static bool get isPreparedForCurrentUser {
    final userId = SupabaseService.currentUserId;
    return userId != null && _preparedUserId == userId;
  }

  /// Performs only the on-device work required before showing account data.
  ///
  /// This deliberately contains no network calls. A returning user can open
  /// cached data immediately, while a different user cannot see the previous
  /// account's cache during the handover.
  ///
  /// Throws [LocalDataNeedsConsent] when the signed-in account would adopt
  /// work made here without one, unless [addLocalDataTo] is that account: the
  /// one the person was shown and agreed to.
  static Future<void> prepareLocal({String? addLocalDataTo}) async {
    if (!SupabaseService.isConfigured) {
      await prepareOffline();
      return;
    }
    final userId = SupabaseService.currentUserId;
    if (userId != null) {
      await prepareLocalForUser(userId, addLocalData: addLocalDataTo == userId);
    } else if (LocalOnlyMode.active.value) {
      await prepareLocalOnly();
    }
  }

  /// [prepareLocal] before the first frame. A sign-in still waiting to be told
  /// whether to add this device's data is left for `AuthenticatedHome` to ask.
  static Future<void> prepareAtStartup() async {
    try {
      await prepareLocal();
    } on LocalDataNeedsConsent {
      // Asked once the app is on screen.
    }
  }

  /// An offline-only build: the cache never has an owner.
  static Future<void> prepareOffline() =>
      SyncService.instance.runExclusiveLocalMutation(_prepareUnowned);

  /// *Continue without account* in a build with accounts. An account cache
  /// still on the device (its session ended without a sign-out) is handed
  /// over first, so local-only use never sees it.
  static Future<void> prepareLocalOnly() async {
    _preparedUserId = null;
    await SyncService.instance.runExclusiveLocalMutation(() async {
      final prefs = await SharedPreferences.getInstance();
      final lastUser = await RecoveryLedger.cacheOwner();
      if (lastUser != null) await _handOver(lastUser, prefs);
      await _setAsideOtherOwners(keep: null);
      await _prepareUnowned();
    });
  }

  static Future<void> _prepareUnowned() async {
    await TrainingBlockRestore().recover(ownerId: null);
    await HiveService.ensureOfflineSplitWorkspace();
    await TrainingBlockMigration().normalizeUnderGate(ownerId: null);
    await ExerciseNameAdoption.run(userId: null);
  }

  static Future<void> prepareLocalForUser(
    String userId, {
    bool addLocalData = false,
  }) async {
    final pending = _preparation;
    if (pending != null) {
      await pending;
    }
    if (_preparedUserId == userId) return;
    _preparedUserId = null;

    final preparation = SyncService.instance.runExclusiveLocalMutation(
      () => _prepareLocalForUser(userId, addLocalData: addLocalData),
    );
    _preparingUserId = userId;
    _preparation = preparation;
    try {
      await preparation;
      _preparedUserId = userId;
    } finally {
      if (_preparingUserId == userId) {
        _preparingUserId = null;
        _preparation = null;
      }
    }
  }

  static Future<void> _prepareLocalForUser(
    String userId, {
    required bool addLocalData,
  }) async {
    final prefs = await SharedPreferences.getInstance();

    final lastUser = await RecoveryLedger.cacheOwner();
    if (lastUser != null && lastUser != userId) {
      // A different account signed in on this device, for example after the
      // previous one's session expired. Its cache leaves before this account
      // sees anything, and what it had not synced is set aside for it.
      await _handOver(lastUser, prefs);
    }
    // No owner: local-only data, data from before accounts, or nothing.
    final unowned = await RecoveryLedger.cacheOwner() == null;
    if (unowned) {
      await _setAsideOtherOwners(keep: userId);
      // Finish unowned durable intents before stamping their fixed identities.
      await TrainingBlockRestore().recover(ownerId: null);
      await HiveService.recoverTrainingOperations(ownerId: null);
      // An untouched local workspace would only add an empty split to the
      // account. Only unowned rows go: anything of this account's stays.
      final local = OwnedRows.inCache(unowned: null)[null];
      if (local != null && !_holdsLocalWork(local)) {
        await HiveService.removeRowsRaw(
          local.graph,
          preferenceUserIds: local.preferences.map((p) => p.userId),
          readAs: local.readAs,
        );
      } else if (local != null && !addLocalData) {
        // Nothing has been given to the account yet, so a sign-in the person
        // backs out of leaves everything here as it was.
        throw LocalDataNeedsConsent(
          userId: userId,
          plans: local.plans.where((p) => p.deletedAt == null).length,
          workouts: local.sessions.where((s) => s.deletedAt == null).length,
        );
      }
    }
    await TrainingBlockRestore().recover(ownerId: userId);
    await RecoveryLedger.setCacheOwner(userId);
    // What this account set aside here earlier comes back first, so its
    // workspace is checked with its own splits in place.
    await _restoreSetAside(userId);

    final isFirstAdoption =
        !await RecoveryLedger.isDone(OwnerStep.adopted, userId);
    // Rows still without an owner under an account's cache are from a sign-in
    // the app stopped in after the person's yes, so it is finished here.
    final adopting = isFirstAdoption || unowned || _holdsUnownedRows();
    if (adopting) {
      // On a sign-in resumed after the app stopped, too: moving is
      // idempotent.
      await _moveCoachData(userId);
      await _dropDeletedLocalSplits();
    }
    await _adoptLocalPreference(userId);

    await HiveService.ensureSplitWorkspace(
      userId,
      // A workspace synthesized on this device must not overwrite the one
      // the account already has on the server: on adoption, or whenever the
      // cache holds none of the account's splits (a handover that stopped
      // after clearing them, say).
      provisional:
          adopting ||
          !HiveService.getAllSplitsRaw().any((s) => s.userId == userId),
    );

    if (adopting) {
      // Stamp unowned rows locally before the UI opens. The following sync
      // pulls remote split metadata first, so a provisional default never
      // overwrites an existing cloud workspace, and adopted rows only add to
      // what the account has: their IDs are new to it.
      await _adoptRows(userId, everything: isFirstAdoption);
      await RecoveryLedger.markDone(OwnerStep.adopted, userId);
    }
    await TrainingBlockMigration().normalizeUnderGate(ownerId: userId);
    if (adopting) await TrainingBlockRestore().removeOwnerRecovery(null);
    await ExerciseNameAdoption.run(userId: userId);
    await LocalOnlyMode.end();
  }

  static bool _holdsUnownedRows() =>
      ExerciseCatalog.stored.any((r) => r.userId == null) ||
      HiveService.getAllSplitsRaw().any((r) => r.userId == null) ||
      HiveService.getAllPlansRaw().any((r) => r.userId == null) ||
      HiveService.getAllSessionsRaw().any((r) => r.userId == null) ||
      HiveService.getAllTrainingBlocksRaw().any((r) => r.userId == null) ||
      HiveService.getAllTrainingWeeksRaw().any((r) => r.userId == null) ||
      HiveService.getAllWorkoutProgressRaw().any((r) => r.userId == null);

  /// Splits deleted in local-only use never reached any server, so neither
  /// did anything in them. Adopted, their tombstones would upload children of
  /// a split the server has never had, which it refuses. They leave the
  /// device instead, with every row under them.
  static Future<void> _dropDeletedLocalSplits() async {
    final ids = {
      for (final s in HiveService.getAllSplitsRaw())
        if (s.userId == null && s.deletedAt != null) s.id,
    };
    if (ids.isEmpty) return;
    bool under(String? splitId) => ids.contains(splitId);
    await HiveService.removeRowsRaw(
      TrainingBlockGraph(
        ownerId: null,
        splits: [
          for (final r in HiveService.getAllSplitsRaw())
            if (ids.contains(r.id)) r,
        ],
        plans: [
          for (final r in HiveService.getAllPlansRaw())
            if (under(r.splitId)) r,
        ],
        sessions: [
          for (final r in HiveService.getAllSessionsRaw())
            if (under(r.splitId)) r,
        ],
        blocks: [
          for (final r in HiveService.getAllTrainingBlocksRaw())
            if (under(r.splitId)) r,
        ],
        weeks: [
          for (final r in HiveService.getAllTrainingWeeksRaw())
            if (under(r.splitId)) r,
        ],
        progress: [
          for (final r in HiveService.getAllWorkoutProgressRaw())
            if (under(r.splitId)) r,
        ],
      ),
    );
  }

  /// The Coach's key, and what it kept about [userId]: their profile and
  /// chats. Each on its own, so one that fails doesn't leave the other.
  static Future<void> _deleteCoachData(String userId) async {
    try {
      await CoachKeySlots.deleteFor(userId);
    } catch (error) {
      debugPrint('Coach key not removed: ${error.runtimeType}');
    }
    try {
      await CoachMemorySlots.deleteFor(userId);
    } catch (error) {
      debugPrint('Coach memory not removed: ${error.runtimeType}');
    }
  }

  /// Signing in from local-only use brings the Coach key, profile and chats
  /// along, so nothing is entered again. They are a convenience, so failing
  /// to move them never stops the account's data from opening.
  static Future<void> _moveCoachData(String userId) async {
    try {
      await CoachKeySlots.moveDeviceKeyTo(userId);
    } catch (error) {
      debugPrint('Coach key not moved: ${error.runtimeType}');
    }
    try {
      await CoachMemorySlots.moveDeviceTo(userId);
    } catch (error) {
      debugPrint('Coach memory not moved: ${error.runtimeType}');
    }
  }

  /// Gives unowned rows to [userId], and marks them for upload. The first
  /// adoption on this device does that to every row, as it always has.
  static Future<void> _adoptRows(
    String userId, {
    required bool everything,
  }) async {
    bool adopts(String? owner) {
      if (owner != null && owner != userId) {
        throw StateError('A row belongs to a different account.');
      }
      return everything || owner == null;
    }

    final now = SyncClock.now();
    for (final d in ExerciseCatalog.stored) {
      if (!adopts(d.userId)) continue;
      await ExerciseCatalog.put(d.copyWith(userId: userId, dirty: true));
    }
    for (final p in HiveService.getAllPlansRaw()) {
      if (!adopts(p.userId)) continue;
      p.userId = userId;
      p.updatedAt ??= now;
      p.dirty = true;
      await HiveService.putPlanRaw(p);
    }
    for (final s in HiveService.getAllSessionsRaw()) {
      if (!adopts(s.userId)) continue;
      s.userId = userId;
      s.updatedAt ??= now;
      s.dirty = true;
      await HiveService.putSessionRaw(s);
    }
    for (final split in HiveService.getAllSplitsRaw()) {
      if (!adopts(split.userId)) continue;
      split.userId = userId;
      // Its plans upload under it, so it must upload too. Its edit stamp
      // stays: a provisional default has none, so the server's copy wins.
      split.dirty = true;
      await HiveService.putSplitRaw(split);
    }
    for (final b in HiveService.getAllTrainingBlocksRaw()) {
      if (!adopts(b.userId)) continue;
      await HiveService.putTrainingBlockRaw(
        b.copyWith(userId: userId, dirty: true),
      );
    }
    for (final w in HiveService.getAllTrainingWeeksRaw()) {
      if (!adopts(w.userId)) continue;
      await HiveService.putTrainingWeekRaw(
        w.copyWith(userId: userId, dirty: true),
      );
    }
    for (final p in HiveService.getAllWorkoutProgressRaw()) {
      if (!adopts(p.userId)) continue;
      await HiveService.putWorkoutProgressRaw(
        p.copyWith(userId: userId, dirty: true),
      );
    }
  }

  /// Local-only use files its active split under [kLocalPreferenceKey]. The
  /// account takes that choice when it has none on this device, without
  /// overriding one it has on the server, and the local entry goes: no
  /// account owns it, so it must never reach sync.
  static Future<void> _adoptLocalPreference(String userId) async {
    final local = HiveService.getSplitPreference(kLocalPreferenceKey);
    if (local == null) return;
    final split = HiveService.getSplitById(local.activeSplitId);
    if (HiveService.getSplitPreference(userId) == null &&
        split != null &&
        split.deletedAt == null) {
      await HiveService.putSplitPreferenceRaw(
        SplitPreference(
          userId: userId,
          activeSplitId: local.activeSplitId,
          dirty: true,
        ),
      );
    }
    await HiveService.deleteSplitPreferenceRaw(kLocalPreferenceKey);
  }

  /// Whether unowned [rows] hold anything someone made: a plan, a workout, a
  /// custom exercise, or a split of their own.
  static bool _holdsLocalWork(OwnedRows rows) {
    final splits = rows.splits.where((s) => s.deletedAt == null).toList();
    return rows.plans.any((p) => p.deletedAt == null) ||
        rows.sessions.any((s) => s.deletedAt == null) ||
        rows.exerciseDefinitions.isNotEmpty ||
        splits.length > 1 ||
        splits.any((s) => s.name != 'My Split');
  }

  /// [owner]'s cache leaves the live boxes: what it had not synced is set
  /// aside for it, and the rest is deleted with its pull cursors and
  /// recovery copies.
  static Future<void> _handOver(String owner, SharedPreferences prefs) async {
    // The cursors go before any row does. Stopped part-way, the account's
    // next sign-in then pulls everything again rather than trusting cursors
    // for rows that are gone.
    for (final key in _pullCursorKeys) {
      await prefs.remove(key);
    }
    await prefs.remove('training_full_pull_$owner');
    await prefs.remove('sync_full_pull_ordered_$owner');
    // Safety copies the split migration once took of the plans and history.
    await prefs.remove('split_scope_backup_plans_$owner');
    await prefs.remove('split_scope_backup_sessions_$owner');
    // A write the app stopped in the middle of is finished first, from its
    // safety copy, so what is set aside is whole. Only then does the safety
    // copy go.
    try {
      await TrainingBlockRestore().recover(ownerId: owner);
      await HiveService.recoverTrainingOperations(ownerId: owner);
      await TrainingBlockRestore().removeOwnerRecovery(owner);
    } catch (error) {
      // A safety copy that can't be applied stays for its owner, whose next
      // sign-in here tries it again. It never blocks the device changing
      // hands.
      debugPrint('Recovery not finished at handover: ${error.runtimeType}');
    }
    for (final rows in OwnedRows.inCache(unowned: owner).values) {
      await _setAsideIfUnsynced(rows);
      await debugAfterSetAside?.call();
      // Exactly the rows just read, not whole boxes: a save that lands while
      // the copy is written stays in the cache, still the account's, and
      // the next preparation sets it aside.
      await HiveService.removeRowsRaw(
        rows.graph,
        preferenceUserIds: rows.preferences.map((p) => p.userId),
        readAs: rows.readAs,
      );
    }
    await HiveService.clearTrainingOperations();
    // The Coach key goes with the account's data, whether that was removed
    // or set aside, on a sign-out or when another account or local-only use
    // takes the device: it is a credential, and pasting it again is the way
    // back. So do the Coach's profile and chats, which are only ever here.
    await _deleteCoachData(owner);
    // Last, so an interrupted handover runs again at the next preparation.
    await RecoveryLedger.setCacheOwner(null);
    _preparedUserId = null;
  }

  /// An unowned cache should hold no account's rows, but an interrupted
  /// handover, or a save that landed after one, can leave some. They go the
  /// way of any handover; [keep]'s rows, and unowned ones, stay.
  static Future<void> _setAsideOtherOwners({required String? keep}) async {
    for (final rows in OwnedRows.inCache(unowned: keep).values) {
      final owner = rows.ownerId;
      if (owner == keep || owner == null) continue;
      await _setAsideIfUnsynced(rows);
      await HiveService.removeRowsRaw(
        rows.graph,
        preferenceUserIds: rows.preferences.map((p) => p.userId),
        readAs: rows.readAs,
      );
      await TrainingBlockRestore().removeOwnerRecovery(owner);
    }
  }

  static Future<void> _setAsideIfUnsynced(OwnedRows rows) async {
    if (rows.ownerId == null || PendingChanges.of(rows).isEmpty) return;
    await AccountSetAside.save(SetAsideCopy.of(rows));
  }

  /// Puts back what [userId] set aside on this device. A row the cache
  /// already holds in a newer version stays. The copy is deleted only once
  /// its rows are on disk.
  static Future<void> _restoreSetAside(String userId) =>
      AccountSetAside.restore(userId, _restoreCopy);

  static Future<void> _restoreCopy(SetAsideCopy copy) async {
    bool keeps(DateTime? current, DateTime? incoming) =>
        current != null && (incoming == null || current.isAfter(incoming));
    final graph = copy.graph;
    final definitions = {for (final d in ExerciseCatalog.stored) d.id: d};
    for (final r in graph.exerciseDefinitions) {
      if (keeps(definitions[r.id]?.updatedAt, r.updatedAt)) continue;
      await ExerciseCatalog.put(r);
    }
    for (final r in graph.splits) {
      if (keeps(HiveService.getSplitById(r.id)?.updatedAt, r.updatedAt)) {
        continue;
      }
      await HiveService.putSplitRaw(r);
    }
    for (final r in graph.plans) {
      if (keeps(HiveService.getPlanById(r.id!)?.updatedAt, r.updatedAt)) {
        continue;
      }
      await HiveService.putPlanRaw(r);
    }
    for (final r in graph.sessions) {
      if (keeps(HiveService.getSessionById(r.id!)?.updatedAt, r.updatedAt)) {
        continue;
      }
      await HiveService.putSessionRaw(r);
    }
    for (final r in graph.blocks) {
      final current = HiveService.getTrainingBlockById(r.id);
      if (keeps(current?.updatedAt, r.updatedAt)) continue;
      await HiveService.putTrainingBlockRaw(r);
    }
    for (final r in graph.weeks) {
      final current = HiveService.getTrainingWeekById(r.id);
      if (keeps(current?.updatedAt, r.updatedAt)) continue;
      await HiveService.putTrainingWeekRaw(r);
    }
    for (final r in graph.progress) {
      final current = HiveService.getWorkoutProgressById(r.id);
      if (keeps(current?.updatedAt, r.updatedAt)) continue;
      await HiveService.putWorkoutProgressRaw(r);
    }
    for (final p in copy.preferences) {
      final current = HiveService.getSplitPreference(p.userId);
      if (keeps(current?.updatedAt, p.updatedAt)) continue;
      await HiveService.putSplitPreferenceRaw(p);
    }
    await HiveService.flushAllWorkoutData();
  }

  /// What the cache holds that the server has not accepted yet.
  static PendingChanges pendingChanges() {
    var total = const PendingChanges();
    for (final rows in OwnedRows.inCache(unowned: null).values) {
      total += PendingChanges.of(rows);
    }
    return total.withNeedsUpdate(
      SyncService.instance.status == SyncStatus.upgradeRequired,
    );
  }

  /// Settings → *Sign out* runs this first: a last sync, then what is still
  /// waiting. Nothing is waiting when everything reached the server, even if
  /// a later pull failed.
  static Future<PendingChanges> syncBeforeSignOut() async {
    await SyncService.instance.syncNow();
    if (!pendingChanges().isEmpty &&
        SyncService.instance.status == SyncStatus.pending) {
      // Changes made while that sync was already running.
      await SyncService.instance.syncNow();
    }
    return pendingChanges();
  }

  /// Ends the session and takes the account's data off this device. Anything
  /// still unsynced is set aside for the account rather than deleted, and
  /// comes back when it signs in here again.
  static Future<void> signOut() async {
    await SyncService.instance.runExclusiveLocalMutation(() async {
      final userId = SupabaseService.currentUserId;
      // Before the session ends, so choosing local-only use on the login
      // screen that follows is never undone.
      await LocalOnlyMode.end();
      try {
        await SupabaseService.signOut();
      } catch (error) {
        // The session leaves the device before the server is told, so an
        // unreachable server does not keep anyone signed in.
        if (SupabaseService.currentUserId != null) rethrow;
        debugPrint('Sign-out did not reach the server: ${error.runtimeType}');
      }
      final prefs = await SharedPreferences.getInstance();
      final owner = await RecoveryLedger.cacheOwner() ?? userId;
      if (owner != null) await _handOver(owner, prefs);
      // The session's account, should the cache have been someone else's.
      if (userId != null && userId != owner) await _deleteCoachData(userId);
    });
  }

  /// Starts or joins the current user's network reconciliation.
  ///
  /// Callers intentionally do not await this on the launch path. Dirty rows
  /// remain queued when the request fails and later mutation/lifecycle events
  /// will retry later.
  static Future<void> syncInBackground() async {
    // Local-only use and offline-only builds have nothing to reconcile.
    if (SupabaseService.currentUserId == null) return;
    try {
      await prepareLocal();
    } on LocalDataNeedsConsent {
      return; // Nothing syncs until the person has answered.
    }
    final userId = SupabaseService.currentUserId;
    if (userId == null) return;

    final pending = _backgroundSync;
    final pendingUserId = _syncingUserId;
    if (pending != null) {
      await pending;
      if (pendingUserId == userId) return;
    }

    final sync = SyncService.instance.syncNow(givesWay: true);
    _syncingUserId = userId;
    _backgroundSync = sync;
    try {
      await sync;
    } finally {
      if (_syncingUserId == userId) {
        _syncingUserId = null;
        _backgroundSync = null;
      }
    }
  }
}
