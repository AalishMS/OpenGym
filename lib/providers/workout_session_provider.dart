import 'package:flutter/foundation.dart';
import '../models/workout_session.dart';
import '../services/exercise_catalog.dart';
import '../services/hive_service.dart';
import '../services/sync_service.dart';
import '../utils/session_order.dart';
import 'split_provider.dart';

/// The active split's completed workouts, newest first.
///
/// [sessions] is a new list whenever its contents change and the same list
/// otherwise, so a reader can compare it by identity to know whether anything
/// it shows could have changed. A draft being autosaved is not in it, so
/// logging a set leaves it alone.
///
/// One-row mutations ([upsertSession], [deleteSession]) update the list in
/// place of a reload. [loadSessions] is the full reload for anything that
/// changes many rows or changes which rows belong: a split change, a sync
/// pull, a restore, an account switch.
class WorkoutSessionProvider with ChangeNotifier {
  final SplitProvider? _splitProvider;
  List<WorkoutSession> _sessions = [];

  /// The [ExerciseCatalog.revision] that [_sessions] was loaded under.
  int? _loadedCatalog;

  /// Reads of the whole history, and one-row updates, since this provider was
  /// created. A test counts them to prove a set costs the same however long
  /// the history is.
  @visibleForTesting
  int fullReloads = 0;
  @visibleForTesting
  int rowUpdates = 0;

  List<WorkoutSession> get sessions => _sessions;

  String? _changedDraft;

  /// While listeners hear of a change: the unfinished workout that was saved,
  /// when that is all that changed. Null for any other change, which may have
  /// touched any row.
  String? get changedDraft => _changedDraft;
  String? get activeSplitId => _splitProvider?.activeSplitId;

  WorkoutSessionProvider([this._splitProvider]) {
    _splitProvider?.addListener(loadSessions);
    loadSessions();
  }

  void loadSessions() {
    fullReloads++;
    final splitId = _splitProvider?.activeSplitId;
    final loaded =
        splitId == null
            ? HiveService.getCompletedSessions()
            : HiveService.getCompletedSessions(splitId: splitId);
    // Every sync reloads, and most bring nothing: the app resuming, or a set
    // uploaded. Keeping the list then keeps everything worked out from it
    // (records, weekly totals, the journal). Rows compare by identity; one
    // that changed was stored as a new object. A renamed exercise changes no
    // row, but it does change what screens show for them.
    final catalog = ExerciseCatalog.revision;
    if (catalog != _loadedCatalog || !listEquals(loaded, _sessions)) {
      _sessions = loaded;
      _loadedCatalog = catalog;
    }
    notifyListeners();
  }

  /// Whether [session] belongs in [sessions]: what [loadSessions] keeps.
  bool _isShown(WorkoutSession session) {
    final splitId = _splitProvider?.activeSplitId;
    return session.deletedAt == null &&
        session.isCompleted &&
        (splitId == null || session.splitId == splitId);
  }

  /// Brings [sessions] up to date with the one row [id] that just changed:
  /// replaces, inserts or removes it, keeping the newest-first order. Rows
  /// that are not shown (a draft, a tombstone, another split's) leave the list
  /// untouched.
  void _applyRow(String id) {
    rowUpdates++;
    final row = HiveService.getSessionById(id);
    final next = row != null && _isShown(row) ? row : null;
    final at = _sessions.indexWhere((s) => s.id == id);
    if (at < 0 && next == null) {
      // Nothing the lists show changed. Listeners that follow every write
      // (the workout screen) still hear about it.
      if (row != null && !row.isCompleted && row.deletedAt == null) {
        _changedDraft = id;
      }
      notifyListeners();
      _changedDraft = null;
      return;
    }
    final updated = List<WorkoutSession>.of(_sessions);
    if (next != null && at >= 0 && _staysInPlace(updated, at, next)) {
      updated[at] = next;
    } else {
      if (at >= 0) updated.removeAt(at);
      if (next != null) updated.insert(_insertionIndex(updated, next), next);
    }
    _sessions = updated;
    notifyListeners();
  }

  /// A replaced row whose neighbours still bracket it keeps its slot.
  bool _staysInPlace(List<WorkoutSession> list, int at, WorkoutSession next) =>
      (at == 0 || compareNewestFirst(list[at - 1], next) <= 0) &&
      (at == list.length - 1 || compareNewestFirst(next, list[at + 1]) <= 0);

  /// Where [next] goes in [list], which is sorted by [compareNewestFirst]:
  /// the slot a full sort would give it.
  int _insertionIndex(List<WorkoutSession> list, WorkoutSession next) {
    var low = 0;
    var high = list.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (compareNewestFirst(list[mid], next) > 0) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    return low;
  }

  /// Upsert-by-id. This is the core fix for the append-only bug: repeated
  /// autosaves of the same (plan, week) session replace ONE row instead of
  /// appending new ones. The session carries its own stable id.
  Future<void> upsertSession(WorkoutSession session) async {
    if (_splitProvider != null) session.splitId ??= _requireActiveSplit();
    await HiveService.upsertSession(session);
    _applyRow(session.id!);
    SyncService.instance.scheduleSync();
  }

  Future<void> deleteSession(String id) async {
    await HiveService.softDeleteSession(id);
    _applyRow(id);
    SyncService.instance.scheduleSync();
  }

  /// Tombstones every session a plan has in [week], logged or not.
  Future<void> deleteSessionsForPlanWeek(
    String planName,
    int week,
    String? splitId,
  ) async {
    await HiveService.deleteSessionForPlanAndWeek(planName, week, splitId);
    loadSessions();
    SyncService.instance.scheduleSync();
  }

  String _requireActiveSplit() {
    final splitId = _splitProvider?.activeSplitId;
    if (splitId == null) throw StateError('No active split is available.');
    return splitId;
  }

  @override
  void dispose() {
    _splitProvider?.removeListener(loadSessions);
    super.dispose();
  }
}
