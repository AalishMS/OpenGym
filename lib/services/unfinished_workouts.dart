import '../models/workout_session.dart';
import 'hive_service.dart';
import 'live_session_index.dart';
import 'sync_service.dart';
import 'workout_completion_service.dart';
import 'workout_progression_service.dart';
import 'workout_timer_notification_service.dart';
import 'workout_today.dart';

/// The stored workout is no longer the one the user was shown: another device
/// finished it or changed its sets.
class WorkoutChangedElsewhere implements Exception {
  const WorkoutChangedElsewhere();

  @override
  String toString() => 'The workout changed on another device.';
}

/// Workouts begun and never finished, for the places that can't open them in
/// the workout screen: their plan is about to be deleted, or already was.
abstract final class UnfinishedWorkouts {
  /// [planId]'s workouts with something to lose: the timer ran or a set was
  /// marked done. A week that was only opened is not one.
  static List<WorkoutSession> ofPlan(String planId) => [
    for (final session in HiveService.getSessions())
      if (session.planId == planId &&
          LiveSessions.isOpen(session) &&
          (session.hasStarted ||
              session.exercises.any((e) => e.sets.any((s) => s.done == true))))
        session,
  ];

  /// Saves [draft] and logs it. Only sets marked done count, unless
  /// [confirmRemaining]. [opened] is the workout as it was before the user
  /// edited it into [draft]; throws [WorkoutChangedElsewhere] when the stored
  /// one is different by now.
  static Future<WorkoutCompletionResult> finish(
    WorkoutSession draft, {
    required bool confirmRemaining,
    required WorkoutSession opened,
  }) async {
    final id = draft.id!;
    // The timer is saved as it changes, so the stored one is the latest.
    final stored = HiveService.getSessionById(id);
    _expectUnchanged(stored, opened);
    final ready = draft.copyWith(
      startedAt: draft.startedAt ?? draft.date,
      timerStartedAt: stored?.timerStartedAt,
      durationSeconds: stored?.durationSeconds ?? 0,
    );
    await HiveService.upsertSession(ready);
    final result = await WorkoutProgressionService(
      ownerId: () => ready.userId,
      writeSession: HiveService.upsertSession,
    ).complete(id, confirmRemaining: confirmRemaining);
    SyncService.instance.scheduleSync();
    await _dismissNotification(id);
    return result;
  }

  /// Deletes [draft], unless the stored one is different by now
  /// ([WorkoutChangedElsewhere]): it may have been logged on another device.
  static Future<void> discard(WorkoutSession draft) async {
    _expectUnchanged(HiveService.getSessionById(draft.id!), draft);
    await HiveService.softDeleteSession(draft.id!);
    SyncService.instance.scheduleSync();
    await _dismissNotification(draft.id!);
  }

  static void _expectUnchanged(WorkoutSession? stored, WorkoutSession seen) {
    if (stored == null || stored.deletedAt != null) return;
    if (stored.isCompleted || !WorkoutToday.sameRows(stored, seen)) {
      throw const WorkoutChangedElsewhere();
    }
  }

  /// Finishes or discards [planId]'s unfinished workouts, which the user saw
  /// as [asked]. Refuses to discard one that has changed since.
  static Future<void> settle(
    String planId,
    List<WorkoutSession> asked, {
    required bool finish,
  }) async {
    final seen = {for (final session in asked) session.id: session};
    for (final session in ofPlan(planId)) {
      if (finish && WorkoutToday.finishCounts(session).performed > 0) {
        await UnfinishedWorkouts.finish(
          session,
          confirmRemaining: false,
          opened: session,
        );
        continue;
      }
      final before = seen[session.id];
      if (before == null || !WorkoutToday.sameRows(before, session)) {
        throw StateError('An unfinished workout changed while asking.');
      }
      await discard(session);
    }
  }

  static Future<void> _dismissNotification(String id) async {
    try {
      final service = WorkoutTimerNotificationService.instance;
      if ((await service.snapshot())?.sessionId == id) await service.dismiss();
    } catch (_) {
      // The workout is saved; the shell clears a stale timer when it resumes.
    }
  }
}
