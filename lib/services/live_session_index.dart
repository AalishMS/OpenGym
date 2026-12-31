import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive_ce.dart';

import '../models/workout_session.dart';
import 'workout_today.dart';

/// The one definition of "the workout the user is in the middle of".
///
/// Both the full scan in `HiveService` and the incremental
/// [LiveSessionIndex] ask it, so they cannot disagree.
abstract final class LiveSessions {
  /// How long a paused workout still counts as in progress. A paused draft
  /// left behind for days is no longer something the user is "in".
  static const Duration pauseWindow = Duration(hours: 12);

  /// Whether [session] can be a live workout at all: an unfinished,
  /// undeleted draft with an id.
  static bool isOpen(WorkoutSession session) =>
      session.deletedAt == null && !session.isCompleted && session.id != null;

  /// The session whose timer is running. There may be only one account-wide.
  static WorkoutSession? running(
    Iterable<WorkoutSession> sessions, {
    String? excludingId,
  }) {
    WorkoutSession? found;
    for (final session in sessions) {
      if (session.id == excludingId || !session.isTimerRunning) continue;
      if (found == null || session.date.isAfter(found.date)) found = session;
    }
    return found;
  }

  /// The running timer if there is one, otherwise the most recently started
  /// paused workout from within [pauseWindow]. One that [isStranded] has no
  /// plan to open it from, so it stays until it is finished or discarded.
  static WorkoutSession? live(
    Iterable<WorkoutSession> sessions, {
    DateTime? now,
    bool Function(WorkoutSession session)? isStranded,
  }) {
    final running = LiveSessions.running(sessions);
    if (running != null) return running;
    final cutoff = (now ?? DateTime.now()).subtract(pauseWindow);
    WorkoutSession? latest;
    for (final session in sessions) {
      final startedAt = session.startedAt;
      if (session.isCompleted || session.id == null || startedAt == null) {
        continue;
      }
      if ((session.durationSeconds ?? 0) <= 0) continue;
      if (startedAt.isBefore(cutoff) && !(isStranded?.call(session) ?? false)) {
        continue;
      }
      if (latest == null || startedAt.isAfter(latest.startedAt!)) {
        latest = session;
      }
    }
    return latest;
  }
}

/// Which workout is live, without naming its changing fields.
typedef LiveRef = ({String id, String? planId});

/// Finds the live workout from one place, kept up to date a row at a time.
///
/// It scans the sessions box once, then follows the box's change events and
/// keeps only the unfinished drafts, so a set logged in a long history costs
/// the same as one logged in a short one. Home and the resume strip both read
/// it instead of rescanning every session on every write.
///
/// The index notifies when a draft changes, was added or removed. [ref]
/// notifies only when the workout [underway] becomes another one, for a
/// reader that cares which workout it is rather than its timer.
class LiveSessionIndex extends ChangeNotifier {
  /// `now` is the clock, replaceable so a test can move past the pause window.
  LiveSessionIndex(this._box, {this._now = DateTime.now, this._isStranded}) {
    _scan();
    _subscription = _box.watch().listen(_onEvent);
    ref = ValueNotifier<LiveRef?>(_refOf(underway));
    _scheduleExpiry();
  }

  final Box<WorkoutSession> _box;
  final DateTime Function() _now;

  /// Whether a workout's plan was deleted (see [LiveSessions.live]).
  final bool Function(WorkoutSession session)? _isStranded;
  Timer? _expiry;
  final Map<String, WorkoutSession> _open = {};
  StreamSubscription<BoxEvent>? _subscription;
  late final ValueNotifier<LiveRef?> ref;

  /// How many times the whole box was scanned to build this index: once.
  @visibleForTesting
  int fullScans = 0;

  Box<WorkoutSession> get box => _box;

  /// The workout in progress, or null.
  WorkoutSession? get live =>
      LiveSessions.live(_open.values, now: _now(), isStranded: _isStranded);

  /// The workout the user is doing, timed or not: [live], or the one whose
  /// sets were ticked off last without starting its timer, which is optional.
  /// Home offers to resume this one and the Coach answers about it. The resume
  /// strip and the one-timer rule stay with [live].
  WorkoutSession? get underway {
    final timed = live;
    if (timed != null) return timed;
    final cutoff = _now().subtract(LiveSessions.pauseWindow);
    WorkoutSession? latest;
    for (final session in _open.values) {
      final edited = session.updatedAt;
      if (edited == null || edited.isBefore(cutoff)) continue;
      if (!session.exercises.any(WorkoutToday.hasPerformed)) continue;
      if (latest == null || edited.isAfter(latest.updatedAt!)) latest = session;
    }
    return latest;
  }

  /// The workout whose timer is running, optionally other than [excludingId].
  WorkoutSession? running({String? excludingId}) =>
      LiveSessions.running(_open.values, excludingId: excludingId);

  void _scan() {
    fullScans++;
    for (final session in _box.values) {
      if (LiveSessions.isOpen(session)) _open[session.id!] = session;
    }
  }

  void _onEvent(BoxEvent event) {
    final key = '${event.key}';
    final value = event.deleted ? null : event.value;
    final wasOpen = _open.containsKey(key);
    final isOpen = value is WorkoutSession && LiveSessions.isOpen(value);
    if (isOpen) {
      _open[key] = value;
    } else {
      _open.remove(key);
    }
    if (!wasOpen && !isOpen) return;
    _publish();
  }

  void _publish() {
    ref.value = _refOf(underway);
    _scheduleExpiry();
    notifyListeners();
  }

  /// A paused workout, or one never timed, stops being the one in progress
  /// once [LiveSessions.pauseWindow] has passed, with no write to say so, so
  /// the index wakes itself then.
  void _scheduleExpiry() {
    _expiry?.cancel();
    _expiry = null;
    final timed = live;
    final current = timed ?? underway;
    final since = timed == null ? current?.updatedAt : timed.startedAt;
    if (current == null || current.isTimerRunning || since == null) return;
    if (timed != null && (_isStranded?.call(timed) ?? false)) return;
    final left = since.add(LiveSessions.pauseWindow).difference(_now());
    _expiry = Timer(
      left.isNegative ? Duration.zero : left + const Duration(milliseconds: 1),
      _publish,
    );
  }

  static LiveRef? _refOf(WorkoutSession? session) =>
      session == null ? null : (id: session.id!, planId: session.planId);

  /// Stops following the box. Whoever owns the index calls it once the box it
  /// watches is replaced.
  void stop() {
    _subscription?.cancel();
    _subscription = null;
    _expiry?.cancel();
    _expiry = null;
  }

  @override
  void dispose() {
    stop();
    ref.dispose();
    super.dispose();
  }
}
