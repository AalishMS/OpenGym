import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/split.dart';
import '../models/split_preference.dart';
import 'account_set_aside.dart';
import 'coach/coach_key_store.dart';
import 'exercise_catalog.dart';
import 'exercise_name_adoption.dart';
import 'hive_service.dart';
import 'local_only_mode.dart';
import 'supabase_service.dart';
import 'split_install_target.dart';
import 'sync_service.dart';
import 'training_block_graph.dart';
import 'training_block_migration.dart';
import 'training_block_restore.dart';

/// Who the on-device cache belongs to, and handing it from one owner to the
/// next.
///
/// The cache holds one owner at a time: the account in `lastUserId`, or
/// nobody (local-only use, or data from before accounts). An account that
/// signs in adopts unowned data. When another account, or local-only use,
/// takes the device, whatever the previous account had not synced is set
/// aside for it ([AccountSetAside]) and comes back only when that account
/// signs in here again; the rest of its cache leaves the device.
class AdoptLocalData {
  AdoptLocalData._();

  static const _lastUserKey = 'lastUserId';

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

  /// The names of the current account's splits that wait on this device for
  /// room (see [WaitingSplits]). Empty with nothing waiting.
  static final ValueNotifier<List<String>> waitingSplits =
      ValueNotifier<List<String>>(const []);

  static String? _adoptionNotice;

  /// Runs in a handover between setting rows aside and removing them, where
  /// a save from a closing screen can land. Tests only.
  @visibleForTesting
  static Future<void> Function()? debugAfterSetAside;

  /// A line for the person about the adoption the last preparation did, once:
  /// splits from this device that wait for room in the account. Null when
  /// everything was adopted.
  static String? takeAdoptionNotice() {
    final notice = _adoptionNotice;
    _adoptionNotice = null;
    return notice;
  }

  /// The account's live split ids on the server, or null when the server
  /// can't be asked. Replaced in tests.
  @visibleForTesting
  static Future<Set<String>?> Function(String userId) accountSplitIds =
      _serverSplitIds;

  static Future<Set<String>?> _serverSplitIds(String userId) async {
    try {
      final rows = await SupabaseService.client
          .from('splits')
          .select('id')
          .eq('user_id', userId)
          .isFilter('deleted_at', null)
          .timeout(const Duration(seconds: 10));
      return {for (final row in rows) row['id'] as String};
    } catch (error) {
      debugPrint('Split count not read: ${error.runtimeType}');
      return null;
    }
  }

  static bool get isPreparedForCurrentUser {
    final userId = SupabaseService.currentUserId;
    return userId != null && _preparedUserId == userId;
  }

  /// Performs only the on-device work required before showing account data.
  ///
  /// This deliberately contains no network calls. A returning user can open
  /// cached data immediately, while a different user cannot see the previous
  /// account's cache during the handover.
  static Future<void> prepareLocal() async {
    if (!SupabaseService.isConfigured) {
      await prepareOffline();
      return;
    }
    final userId = SupabaseService.currentUserId;
    if (userId != null) {
      await prepareLocalForUser(userId);
    } else if (LocalOnlyMode.active.value) {
      await prepareLocalOnly();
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
    waitingSplits.value = const [];
    await SyncService.instance.runExclusiveLocalMutation(() async {
      final prefs = await SharedPreferences.getInstance();
      final lastUser = prefs.getString(_lastUserKey);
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

  static Future<void> prepareLocalForUser(String userId) async {
    final pending = _preparation;
    if (pending != null) {
      await pending;
    }
    if (_preparedUserId == userId) return;
    _preparedUserId = null;

    final preparation = SyncService.instance.runExclusiveLocalMutation(
      () => _prepareLocalForUser(userId),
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

  static Future<void> _prepareLocalForUser(String userId) async {
    final prefs = await SharedPreferences.getInstance();

    final lastUser = prefs.getString(_lastUserKey);
    if (lastUser != null && lastUser != userId) {
      // A different account signed in on this device, for example after the
      // previous one's session expired. Its cache leaves before this account
      // sees anything, and what it had not synced is set aside for it.
      await _handOver(lastUser, prefs);
    }
    // No owner: local-only data, data from before accounts, or nothing.
    final unowned = prefs.getString(_lastUserKey) == null;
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
        );
      }
      await _moveCoachKey(userId);
    }
    await TrainingBlockRestore().recover(ownerId: userId);
    await prefs.setString(_lastUserKey, userId);
    // What this account set aside here earlier comes back first, so its
    // workspace is checked with its own splits in place.
    await _restoreSetAside(userId);

    final adoptedKey = 'adopted_$userId';
    final isFirstAdoption = prefs.getBool(adoptedKey) != true;
    final adopting = isFirstAdoption || unowned;
    // Before the local active split is adopted, so a split that has to wait
    // isn't made the account's active one.
    if (adopting) await _fitLocalSplits(userId);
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
      await prefs.setBool(adoptedKey, true);
    }
    await TrainingBlockMigration().normalizeUnderGate(ownerId: userId);
    if (adopting) await TrainingBlockRestore().removeOwnerRecovery(null);
    await ExerciseNameAdoption.run(userId: userId);
    await LocalOnlyMode.end();
    await _publishWaiting(userId);
  }

  /// Signing in from local-only use brings the Coach key along, so it isn't
  /// pasted again. A key is a convenience, so failing to move it never stops
  /// the account's data from opening.
  static Future<void> _moveCoachKey(String userId) async {
    try {
      await CoachKeySlots.moveDeviceKeyTo(userId);
    } catch (error) {
      debugPrint('Coach key not moved: ${error.runtimeType}');
    }
  }

  /// An account holds at most [kMaxSplits] live splits, and the server
  /// refuses one more, which would leave it and everything in it unsynced.
  /// So the device's own splits are adopted only as far as the account has
  /// room: the active one first, then those with plans or workouts, then the
  /// oldest. The rest wait on this device, whole and still unsynced, owned by
  /// the account ([WaitingSplits]), and come back once there is room
  /// ([bringBackWaitingSplits]).
  ///
  /// The room is the server's count, asked here, inside the mutation gate, so
  /// no sync can upload an adopted split first. When the server can't be
  /// asked, every split waits: nothing is adopted blind, and the first sync
  /// that pulls the account's splits brings back what fits.
  static Future<void> _fitLocalSplits(String userId) async {
    final local = [
      for (final s in HiveService.getSplits())
        if (s.userId == null) s,
    ];
    if (local.isEmpty) return;
    final server = await accountSplitIds(userId);
    final List<Split> waiting;
    if (server == null) {
      waiting = local;
      _adoptionNotice =
          'Your splits from this device are added to your account at the '
          'next sync.';
    } else {
      final taken = {
        ...server,
        for (final s in HiveService.getSplits())
          if (s.userId == userId) s.id,
      };
      final room = math.max(0, kMaxSplits - taken.length);
      waiting = _adoptionOrder(local).skip(room).toList();
      if (waiting.isNotEmpty) {
        final count = waiting.length;
        _adoptionNotice =
            '$count ${count == 1 ? 'split is' : 'splits are'} kept on this '
            'device: your account holds at most $kMaxSplits. Delete a split '
            'to make room.';
      }
    }
    if (waiting.isEmpty) return;
    final ids = {for (final s in waiting) s.id};
    final rows = TrainingBlockGraph(
      ownerId: null,
      splits: [
        for (final s in HiveService.getAllSplitsRaw())
          if (ids.contains(s.id)) s,
      ],
      plans: [
        for (final r in HiveService.getAllPlansRaw())
          if (ids.contains(r.splitId)) r,
      ],
      sessions: [
        for (final r in HiveService.getAllSessionsRaw())
          if (ids.contains(r.splitId)) r,
      ],
      blocks: [
        for (final r in HiveService.getAllTrainingBlocksRaw())
          if (ids.contains(r.splitId)) r,
      ],
      weeks: [
        for (final r in HiveService.getAllTrainingWeeksRaw())
          if (ids.contains(r.splitId)) r,
      ],
      progress: [
        for (final r in HiveService.getAllWorkoutProgressRaw())
          if (ids.contains(r.splitId)) r,
      ],
    );
    // Saved before the rows leave the cache: stopped in between, the next
    // preparation finds them in both places and this runs again.
    await WaitingSplits.save(
      SetAsideCopy(graph: _unsynced(rows.ownedBy(userId)), preferences: []),
    );
    await HiveService.removeRowsRaw(rows);
  }

  /// Every row of [graph] marked for upload: none of it is on the server.
  static TrainingBlockGraph _unsynced(TrainingBlockGraph graph) =>
      graph.copyWith(
        splits: [for (final r in graph.splits) r.copyWith(dirty: true)],
        plans: [for (final r in graph.plans) r.copyWith(dirty: true)],
        sessions: [for (final r in graph.sessions) r.copyWith(dirty: true)],
        blocks: [for (final r in graph.blocks) r.copyWith(dirty: true)],
        weeks: [for (final r in graph.weeks) r.copyWith(dirty: true)],
        progress: [for (final r in graph.progress) r.copyWith(dirty: true)],
      );

  /// The order local splits are adopted in when not all of them fit.
  static List<Split> _adoptionOrder(List<Split> splits) {
    final active =
        HiveService.getSplitPreference(kLocalPreferenceKey)?.activeSplitId;
    bool holdsWork(Split split) =>
        HiveService.getPlans(splitId: split.id).isNotEmpty ||
        HiveService.getSessions(splitId: split.id).isNotEmpty;
    int rank(Split split) =>
        split.id == active
            ? 0
            : holdsWork(split)
            ? 1
            : 2;
    return [...splits]..sort((a, b) {
      final byRank = rank(a).compareTo(rank(b));
      return byRank != 0 ? byRank : a.createdAt.compareTo(b.createdAt);
    });
  }

  /// Puts back the current account's waiting splits, as many as it has room
  /// for now. The room is counted in the cache, which holds the account's
  /// splits once a sync has pulled them here (the splits pull cursor says
  /// so, even when that sync failed later on); until then nothing comes
  /// back. An untouched `My Split` of the account's gives up its place: one
  /// synthesized while the cache was empty must not take a slot from the
  /// person's own splits, or be a sixth the server refuses.
  ///
  /// Runs after each background sync and after a split is deleted. Never
  /// throws: what doesn't come back keeps waiting.
  static Future<void> bringBackWaitingSplits() async {
    try {
      final userId = SupabaseService.currentUserId;
      if (userId == null) return;
      var changed = false;
      if (await WaitingSplits.exists(userId)) {
        await SyncService.instance.runExclusiveLocalMutation(() async {
          if (SupabaseService.currentUserId != userId) return;
          changed = await _bringBack(userId);
        });
      }
      await _publishWaiting(userId);
      if (changed) SyncService.instance.notifyLocalChange();
    } catch (error) {
      debugPrint('Waiting splits not brought back: ${error.runtimeType}');
    }
  }

  static Future<bool> _bringBack(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(_lastUserKey) != userId ||
        prefs.getString('splits_last_pulled') == null) {
      return false;
    }
    final copy = await WaitingSplits.read(userId);
    if (copy == null) return false;
    final graph = copy.graph;
    final live = HiveService.getSplits();
    final candidates =
        graph.splits
            .where(
              (s) =>
                  s.deletedAt == null && HiveService.getSplitById(s.id) == null,
            )
            .toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final placeholder =
        live
            .where((s) => SplitInstallTarget.isUntouchedDefault(s, userId))
            .firstOrNull;
    final room = kMaxSplits - live.length + (placeholder == null ? 0 : 1);
    final coming = candidates.take(math.max(0, room)).toList();
    final surplus = live.length > kMaxSplits;
    if (coming.isEmpty && !(surplus && placeholder != null)) {
      // Only what is still away keeps waiting.
      await WaitingSplits.replace(userId, _remaining(copy));
      return false;
    }
    // Splits deleted before they ever reached the account come along with
    // the first that does, so nothing of theirs is left waiting.
    final ids = {
      for (final s in coming) s.id,
      if (coming.isNotEmpty)
        for (final s in graph.splits)
          if (s.deletedAt != null) s.id,
    };
    for (final r in graph.splits.where((r) => ids.contains(r.id))) {
      if (HiveService.getSplitById(r.id) == null) {
        await HiveService.putSplitRaw(r.copyWith(dirty: true));
      }
    }
    for (final r in graph.blocks.where((r) => ids.contains(r.splitId))) {
      if (HiveService.getTrainingBlockById(r.id) == null) {
        await HiveService.putTrainingBlockRaw(r.copyWith(dirty: true));
      }
    }
    for (final r in graph.weeks.where((r) => ids.contains(r.splitId))) {
      if (HiveService.getTrainingWeekById(r.id) == null) {
        await HiveService.putTrainingWeekRaw(r.copyWith(dirty: true));
      }
    }
    for (final r in graph.plans.where((r) => ids.contains(r.splitId))) {
      if (HiveService.getPlanById(r.id!) == null) {
        await HiveService.putPlanRaw(r.copyWith(dirty: true));
      }
    }
    for (final r in graph.sessions.where((r) => ids.contains(r.splitId))) {
      if (HiveService.getSessionById(r.id!) == null) {
        await HiveService.putSessionRaw(r.copyWith(dirty: true));
      }
    }
    for (final r in graph.progress.where((r) => ids.contains(r.splitId))) {
      if (HiveService.getWorkoutProgressById(r.id) == null) {
        await HiveService.putWorkoutProgressRaw(r.copyWith(dirty: true));
      }
    }
    if (placeholder != null) {
      await HiveService.softDeleteSplitUnderGate(
        userId: userId,
        splitId: placeholder.id,
        replacementSplitId:
            coming.firstOrNull?.id ??
            live.firstWhere((s) => s.id != placeholder.id).id,
      );
    }
    await HiveService.flushAllWorkoutData();
    await TrainingBlockMigration().normalizeUnderGate(ownerId: userId);
    await WaitingSplits.replace(userId, _remaining(copy));
    return true;
  }

  /// [copy] without the splits now in the cache, and their rows.
  static SetAsideCopy? _remaining(SetAsideCopy copy) {
    final away = {
      for (final s in copy.graph.splits)
        if (HiveService.getSplitById(s.id) == null) s.id,
    };
    if (!copy.graph.splits.any(
      (s) => s.deletedAt == null && away.contains(s.id),
    )) {
      return null;
    }
    final g = copy.graph;
    return SetAsideCopy(
      graph: g.copyWith(
        splits: [
          for (final r in g.splits)
            if (away.contains(r.id)) r,
        ],
        plans: [
          for (final r in g.plans)
            if (away.contains(r.splitId)) r,
        ],
        sessions: [
          for (final r in g.sessions)
            if (away.contains(r.splitId)) r,
        ],
        blocks: [
          for (final r in g.blocks)
            if (away.contains(r.splitId)) r,
        ],
        weeks: [
          for (final r in g.weeks)
            if (away.contains(r.splitId)) r,
        ],
        progress: [
          for (final r in g.progress)
            if (away.contains(r.splitId)) r,
        ],
      ),
      preferences: const [],
    );
  }

  static Future<void> _publishWaiting(String userId) async {
    final names = await _waitingNames(userId);
    if (!listEquals(names, waitingSplits.value)) waitingSplits.value = names;
  }

  static Future<List<String>> _waitingNames(String userId) async {
    final copy = await WaitingSplits.read(userId);
    if (copy == null) return const [];
    final splits =
        copy.graph.splits
            .where(
              (s) =>
                  s.deletedAt == null && HiveService.getSplitById(s.id) == null,
            )
            .toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return [for (final s in splits) s.name];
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

    final now = DateTime.now();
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
      );
    }
    await HiveService.clearTrainingOperations();
    // Last, so an interrupted handover runs again at the next preparation.
    await prefs.remove(_lastUserKey);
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
      final owner = prefs.getString(_lastUserKey) ?? userId;
      if (owner != null) await _handOver(owner, prefs);
      waitingSplits.value = const [];
      // The Coach key goes with the account's data, whether that was
      // removed or set aside: it is a credential, and pasting it again is
      // the way back.
      for (final account in {
        if (userId != null) userId,
        if (owner != null) owner,
      }) {
        try {
          await CoachKeySlots.deleteFor(account);
        } catch (error) {
          debugPrint('Coach key not removed: ${error.runtimeType}');
        }
      }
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
    await prepareLocal();
    final userId = SupabaseService.currentUserId;
    if (userId == null) return;

    final pending = _backgroundSync;
    final pendingUserId = _syncingUserId;
    if (pending != null) {
      await pending;
      if (pendingUserId == userId) return;
    }

    final sync = SyncService.instance.syncNow();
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
    await bringBackWaitingSplits();
  }
}
