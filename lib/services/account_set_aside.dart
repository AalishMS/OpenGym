import 'dart:convert';

import '../models/exercise_definition.dart';
import '../models/split.dart';
import '../models/split_preference.dart';
import '../models/training_block.dart';
import '../models/training_week.dart';
import '../models/workout_plan.dart';
import '../models/workout_progress.dart';
import '../models/workout_session.dart';
import 'exercise_catalog.dart';
import 'hive_service.dart';
import 'training_block_graph.dart';
import 'training_recovery_snapshots.dart';

export 'hive_service.dart' show kLocalPreferenceKey;

/// How much the local cache holds that the server has not accepted yet.
class PendingChanges {
  const PendingChanges({
    this.workouts = 0,
    this.plans = 0,
    this.other = 0,
    this.needsUpdate = false,
  });

  /// Workouts logged, edited or deleted.
  final int workouts;

  /// Plans created, edited or deleted.
  final int plans;

  /// Everything else: splits, blocks and weeks, progress, the active split
  /// and custom exercises.
  final int other;

  /// The server only takes this account's changes from a newer OpenGym.
  final bool needsUpdate;

  int get total => workouts + plans + other;
  bool get isEmpty => total == 0;

  PendingChanges operator +(PendingChanges more) => PendingChanges(
    workouts: workouts + more.workouts,
    plans: plans + more.plans,
    other: other + more.other,
    needsUpdate: needsUpdate || more.needsUpdate,
  );

  PendingChanges withNeedsUpdate(bool value) => PendingChanges(
    workouts: workouts,
    plans: plans,
    other: other,
    needsUpdate: value,
  );

  factory PendingChanges.of(OwnedRows rows, {bool needsUpdate = false}) =>
      PendingChanges(
        workouts: rows.sessions.where((r) => r.dirty == true).length,
        plans: rows.plans.where((r) => r.dirty == true).length,
        other:
            rows.splits.where((r) => r.dirty == true).length +
            rows.blocks.where((r) => r.dirty == true).length +
            rows.weeks.where((r) => r.dirty == true).length +
            rows.progress.where((r) => r.dirty == true).length +
            rows.exerciseDefinitions.where((r) => r.dirty).length +
            rows.preferences.where((r) => r.dirty == true).length,
        needsUpdate: needsUpdate,
      );

  /// What is waiting, as a sentence: *2 workouts and 1 plan haven't reached
  /// your account yet.* Smaller changes are only named when nothing else is
  /// waiting, since a logged workout usually brings a few with it.
  String get sentence {
    String count(int n, String one, String many) => '$n ${n == 1 ? one : many}';
    final parts = [
      if (workouts > 0) count(workouts, 'workout', 'workouts'),
      if (plans > 0) count(plans, 'plan', 'plans'),
    ];
    if (parts.isEmpty) parts.add(count(other, 'change', 'changes'));
    final named = workouts + plans > 0 ? workouts + plans : other;
    final subject =
        parts.length == 1 ? parts.single : '${parts.first} and ${parts.last}';
    return '$subject ${named == 1 ? "hasn't" : "haven't"} reached your '
        'account yet.';
  }
}

/// One owner's rows in the local cache, tombstones and sync flags included.
class OwnedRows {
  OwnedRows(this.ownerId);

  final String? ownerId;
  final List<ExerciseDefinition> exerciseDefinitions = [];
  final List<Split> splits = [];
  final List<WorkoutPlan> plans = [];
  final List<WorkoutSession> sessions = [];
  final List<TrainingBlock> blocks = [];
  final List<TrainingWeek> weeks = [];
  final List<WorkoutProgress> progress = [];
  final List<SplitPreference> preferences = [];

  /// Each row's stamps as [inCache] read them, by `kind/id`. The rows above
  /// are the live Hive objects, which a save may edit in place; these are
  /// not, so `HiveService.removeRowsRaw` can tell a row changed since.
  final Map<String, RowStamp> readAs = {};

  bool get isEmpty =>
      exerciseDefinitions.isEmpty &&
      splits.isEmpty &&
      plans.isEmpty &&
      sessions.isEmpty &&
      blocks.isEmpty &&
      weeks.isEmpty &&
      progress.isEmpty &&
      preferences.isEmpty;

  TrainingBlockGraph get graph => TrainingBlockGraph(
    ownerId: ownerId,
    exerciseDefinitions: exerciseDefinitions,
    splits: splits,
    plans: plans,
    sessions: sessions,
    blocks: blocks,
    weeks: weeks,
    progress: progress,
  );

  /// Every row in the local cache, grouped by the account it belongs to. A
  /// row without an owner, and the local-only preference, belong to
  /// [unowned]: the account the cache is being handed over from, or null for
  /// a local-only cache.
  static Map<String?, OwnedRows> inCache({required String? unowned}) {
    final groups = <String?, OwnedRows>{};
    OwnedRows of(String? userId) {
      final owner =
          userId == null || userId == kLocalPreferenceKey ? unowned : userId;
      return groups.putIfAbsent(owner, () => OwnedRows(owner));
    }

    RowStamp stamp(DateTime? updatedAt, bool? dirty, DateTime? deletedAt) => (
      updatedAt: updatedAt,
      dirty: dirty,
      deletedAt: deletedAt,
    );
    for (final r in ExerciseCatalog.stored) {
      of(r.userId)
        ..exerciseDefinitions.add(r)
        ..readAs['exercise/${r.id}'] = stamp(r.updatedAt, r.dirty, null);
    }
    for (final r in HiveService.getAllSplitsRaw()) {
      of(r.userId)
        ..splits.add(r)
        ..readAs['split/${r.id}'] = stamp(r.updatedAt, r.dirty, r.deletedAt);
    }
    for (final r in HiveService.getAllPlansRaw()) {
      of(r.userId)
        ..plans.add(r)
        ..readAs['plan/${r.id}'] = stamp(r.updatedAt, r.dirty, r.deletedAt);
    }
    for (final r in HiveService.getAllSessionsRaw()) {
      of(r.userId)
        ..sessions.add(r)
        ..readAs['session/${r.id}'] = stamp(r.updatedAt, r.dirty, r.deletedAt);
    }
    for (final r in HiveService.getAllTrainingBlocksRaw()) {
      of(r.userId)
        ..blocks.add(r)
        ..readAs['block/${r.id}'] = stamp(r.updatedAt, r.dirty, r.deletedAt);
    }
    for (final r in HiveService.getAllTrainingWeeksRaw()) {
      of(r.userId)
        ..weeks.add(r)
        ..readAs['week/${r.id}'] = stamp(r.updatedAt, r.dirty, r.deletedAt);
    }
    for (final r in HiveService.getAllWorkoutProgressRaw()) {
      of(r.userId)
        ..progress.add(r)
        ..readAs['progress/${r.id}'] = stamp(r.updatedAt, r.dirty, r.deletedAt);
    }
    for (final r in HiveService.getAllSplitPreferencesRaw()) {
      of(r.userId).preferences.add(r);
    }
    return groups;
  }
}

/// An account's copy of its data, kept on this device while another account
/// or local-only use has the device, because some of it had not synced.
///
/// It is the account's whole cache as it was, not only the unsynced rows, so
/// it comes back as a graph that was valid when it left. Clean rows stay
/// clean and unsynced rows stay dirty, so the next sync sends only what the
/// server has not seen.
class SetAsideCopy {
  SetAsideCopy({required this.graph, required this.preferences});

  final TrainingBlockGraph graph;
  final List<SplitPreference> preferences;

  String get ownerId => graph.ownerId!;

  /// [rows] of an account, stamped with it: a row that had no owner was in
  /// that account's cache, so it was that account's.
  factory SetAsideCopy.of(OwnedRows rows) => SetAsideCopy(
    graph: rows.graph.ownedBy(rows.ownerId!),
    preferences: List.of(rows.preferences),
  );

  /// This copy over [older]: a row in both comes from this one, which left
  /// the live cache later.
  SetAsideCopy over(SetAsideCopy older) {
    List<T> merge<T>(List<T> old, List<T> current, String? Function(T) id) {
      final byId = <String?, T>{for (final r in old) id(r): r};
      for (final r in current) {
        byId[id(r)] = r;
      }
      return byId.values.toList();
    }

    final a = older.graph;
    final b = graph;
    return SetAsideCopy(
      graph: TrainingBlockGraph(
        ownerId: b.ownerId,
        exerciseDefinitions: merge(
          a.exerciseDefinitions,
          b.exerciseDefinitions,
          (r) => r.id,
        ),
        splits: merge(a.splits, b.splits, (r) => r.id),
        plans: merge(a.plans, b.plans, (r) => r.id),
        sessions: merge(a.sessions, b.sessions, (r) => r.id),
        blocks: merge(a.blocks, b.blocks, (r) => r.id),
        weeks: merge(a.weeks, b.weeks, (r) => r.id),
        progress: merge(a.progress, b.progress, (r) => r.id),
      ),
      preferences: merge(older.preferences, preferences, (r) => r.userId),
    );
  }

  Map<String, dynamic> toJson() => {
    'version': 1,
    'ownerId': ownerId,
    'graph': graph.toJson(),
    'preferences': [
      for (final p in preferences)
        {
          'userId': p.userId,
          'activeSplitId': p.activeSplitId,
          'updatedAt': p.updatedAt?.toIso8601String(),
          'dirty': p.dirty,
        },
    ],
  };

  factory SetAsideCopy.fromJson(Map<String, dynamic> json) {
    if (json['version'] != 1) {
      throw const FormatException('Unknown set-aside copy version.');
    }
    final graph = TrainingBlockGraph.fromJson(
      Map<String, dynamic>.from(json['graph'] as Map),
    );
    if (graph.ownerId == null || graph.ownerId != json['ownerId']) {
      throw const FormatException('The set-aside copy has no owner.');
    }
    return SetAsideCopy(
      graph: graph,
      preferences: [
        for (final dynamic row in json['preferences'] as List)
          SplitPreference(
            userId: (row as Map)['userId'] as String,
            activeSplitId: row['activeSplitId'] as String,
            updatedAt:
                row['updatedAt'] == null
                    ? null
                    : DateTime.parse(row['updatedAt'] as String),
            dirty: row['dirty'] as bool?,
          ),
      ],
    );
  }
}

/// Per-account set-aside copies, stored like the training recovery snapshots:
/// a native file written and flushed beside the Hive boxes, then renamed into
/// place, or an IndexedDB entry on the web. An interrupted write leaves the
/// previous copy whole. Only the owner's own sign-in on this device reads one.
///
/// An owner can have a few copies. A copy that can't be read is never
/// overwritten or deleted, since it may be the only record of something; the
/// next copy goes beside it, and restoring takes every copy that reads.
abstract final class AccountSetAside {
  static const SetAsideStore _store = SetAsideStore('set-aside');

  static String path(String ownerId) => _store.path(ownerId);

  static Future<bool> exists(String ownerId) => _store.exists(ownerId);

  /// Every copy of [ownerId]'s that reads, as one, or null when none does.
  static Future<SetAsideCopy?> read(String ownerId) => _store.read(ownerId);

  /// Saves [copy] over the copy already set aside for the same account.
  static Future<void> save(SetAsideCopy copy) => _store.save(copy);

  /// Hands each copy of [ownerId]'s that reads to [restore], oldest first,
  /// and removes it once [restore] returns. A copy that can't be read stays.
  static Future<void> restore(
    String ownerId,
    Future<void> Function(SetAsideCopy copy) restore,
  ) => _store.restore(ownerId, restore);

  static Future<void> remove(String ownerId) => _store.remove(ownerId);
}

/// Copies of an account's rows kept off the live cache, a few per owner.
class SetAsideStore {
  const SetAsideStore(this.kind);

  /// Names the directory (or IndexedDB prefix) the copies live in.
  final String kind;

  /// Copies that can't be read, kept beside the newer ones, before saving
  /// gives up. Reaching it takes that many corrupt files in a row.
  static const int maxCopies = 8;

  String path(String ownerId, [int index = 0]) =>
      TrainingRecoverySnapshots.path(
        kind,
        Uri.encodeComponent(index == 0 ? ownerId : '$ownerId~$index'),
      );

  Future<bool> exists(String ownerId) async {
    for (var index = 0; index < maxCopies; index++) {
      if (await TrainingRecoverySnapshots.exists(path(ownerId, index))) {
        return true;
      }
    }
    return false;
  }

  /// [ownerId]'s copies that read, each with where it is, oldest slot first.
  Future<List<(String, SetAsideCopy)>> _readable(String ownerId) async {
    final copies = <(String, SetAsideCopy)>[];
    for (var index = 0; index < maxCopies; index++) {
      final location = path(ownerId, index);
      if (!await TrainingRecoverySnapshots.exists(location)) continue;
      final copy = await _tryRead(location);
      if (copy == null) continue;
      if (copy.ownerId != ownerId) {
        throw StateError('The set-aside copy belongs to another account.');
      }
      copies.add((location, copy));
    }
    return copies;
  }

  static Future<SetAsideCopy?> _tryRead(String location) async {
    try {
      return SetAsideCopy.fromJson(
        Map<String, dynamic>.from(
          jsonDecode(await TrainingRecoverySnapshots.read(location)) as Map,
        ),
      );
    } on Object {
      // Kept as it is: it may be the only record of something.
      return null;
    }
  }

  Future<SetAsideCopy?> read(String ownerId) async {
    SetAsideCopy? merged;
    for (final (_, copy) in await _readable(ownerId)) {
      merged = merged == null ? copy : copy.over(merged);
    }
    return merged;
  }

  /// Merges [copy] into the first copy of its owner that reads, or writes it
  /// in the first free slot. A copy that can't be read is stepped over.
  Future<void> save(SetAsideCopy copy) async {
    final owner = copy.ownerId;
    for (var index = 0; index < maxCopies; index++) {
      final location = path(owner, index);
      if (await TrainingRecoverySnapshots.exists(location)) {
        final existing = await _tryRead(location);
        if (existing == null) continue;
        if (existing.ownerId != owner) {
          throw StateError('The set-aside copy belongs to another account.');
        }
        await TrainingRecoverySnapshots.write(
          location,
          jsonEncode(copy.over(existing).toJson()),
        );
        return;
      }
      await TrainingRecoverySnapshots.write(
        location,
        jsonEncode(copy.toJson()),
      );
      return;
    }
    throw StateError('Too many unreadable set-aside copies.');
  }

  Future<void> restore(
    String ownerId,
    Future<void> Function(SetAsideCopy copy) restore,
  ) async {
    for (final (location, copy) in await _readable(ownerId)) {
      await restore(copy);
      await _removeAt(location);
    }
  }

  /// Removes [ownerId]'s copies; with [onlyReadable], a copy that can't be
  /// read stays.
  Future<void> remove(String ownerId, {bool onlyReadable = false}) async {
    for (var index = 0; index < maxCopies; index++) {
      final location = path(ownerId, index);
      if (onlyReadable &&
          await TrainingRecoverySnapshots.exists(location) &&
          await _tryRead(location) == null) {
        continue;
      }
      await _removeAt(location);
    }
  }

  static Future<void> _removeAt(String location) async {
    for (final candidate in [location, '$location.pending']) {
      await TrainingRecoverySnapshots.remove(candidate);
    }
  }
}
