import 'package:flutter/foundation.dart';

import '../models/workout_session.dart';
import 'hive_service.dart';
import 'workout_timer_notification_service.dart';

/// Only one workout's timer may run, account-wide. Start asks about any
/// other workout still saved as running; these are the storage sides of
/// that question.
class RunningTimerConflicts {
  /// Saves a workout, as the session provider's `upsertSession` does.
  final Future<void> Function(WorkoutSession session) writeSession;

  /// Reads the timer notification's state, which can be ahead of Hive.
  /// Null reads the real notification.
  final Future<WorkoutTimerNotificationSnapshot?> Function()? snapshot;

  RunningTimerConflicts({required this.writeSession, this.snapshot});

  /// Another workout than [currentId] still saved with a running timer, or
  /// null. A Pause or Stop the notification took while Flutter was suspended
  /// is applied first, so an old Hive flag never blocks Start. Returns null
  /// without deciding when [isActive] turns false while the notification is
  /// read.
  Future<WorkoutSession?> otherRunning(
    String? currentId, {
    required bool Function() isActive,
  }) async {
    final other = HiveService.getRunningSession(excludingId: currentId);
    if (other == null) return null;
    WorkoutTimerNotificationSnapshot? snapshot;
    try {
      snapshot =
          await (this.snapshot ??
              WorkoutTimerNotificationService.instance.snapshot)();
    } catch (error) {
      // Hive still supports timers when notification controls are unavailable.
      debugPrint('Could not read workout timer notification: $error');
    }
    if (!isActive()) return null;
    if (snapshot?.sessionId == other.id && !snapshot!.isRunning) {
      // Pause/Stop can run in Android while Flutter is suspended. Apply that
      // state before deciding whether an old Hive flag should block Start.
      final latest = HiveService.getSessionById(other.id!);
      if (latest != null && latest.deletedAt == null && latest.isTimerRunning) {
        await writeSession(
          latest.copyWith(
            timerStartedAt: null,
            durationSeconds: snapshot.accumulatedSeconds,
          ),
        );
      }
    }
    return HiveService.getRunningSession(excludingId: currentId);
  }

  /// Pauses [conflict] after the user agreed to. It is read again first, so
  /// a notification action or a sync while the question was open cannot make
  /// this write an older copy of its sets. Returns the paused copy, or null
  /// when it is no longer running.
  Future<WorkoutSession?> pause(WorkoutSession conflict) async {
    final latest = HiveService.getSessionById(conflict.id!);
    if (latest == null || latest.deletedAt != null || !latest.isTimerRunning) {
      return null;
    }
    final paused = latest.copyWith(
      timerStartedAt: null,
      durationSeconds: latest.elapsedSeconds(),
    );
    await writeSession(paused);
    return paused;
  }
}
