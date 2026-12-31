import '../models/statistics.dart';
import '../models/workout_session.dart';
import 'hive_service.dart';
import 'pr_tracking_service.dart';
import 'statistics_analytics_service.dart';
import 'workout_today.dart';

class WorkoutCompletionResult {
  final WorkoutSession session;

  /// The records the logged workout set, one event per exercise, judged by
  /// `StatisticsAnalyticsService.recordEvents` against the split's earlier
  /// workouts, so they match what Stats and History show for it.
  final List<RecordEvent> records;

  /// The heaviest-weight subset of [records], in the shape the workout
  /// screen's record dialog reads. A later task replaces the dialog and
  /// removes this field together with `PRResult`.
  final List<PRResult> personalRecords;
  final bool progressPending;

  const WorkoutCompletionResult({
    required this.session,
    required this.records,
    required this.personalRecords,
    this.progressPending = false,
  });
}

/// Finalizes a draft as one aggregate write. No draft is mutated before the
/// upsert succeeds, so callers can safely leave their current timer active and
/// retry after an error.
class WorkoutCompletionService {
  static Future<WorkoutCompletionResult> complete(
    WorkoutSession draft, {
    DateTime? now,
    bool confirmRemaining = false,
    List<WorkoutSession>? history,
    Future<void> Function(WorkoutSession session)? upsert,
  }) async {
    if (draft.isCompleted) {
      return WorkoutCompletionResult(
        session: draft,
        records: const [],
        personalRecords: const [],
      );
    }
    if (!WorkoutToday.isBegun(draft)) {
      throw StateError('Mark a set done before logging this workout.');
    }

    final stoppedAt = now ?? DateTime.now();
    // Without the timer nobody measured it, so the log says nothing.
    final finalDuration =
        draft.hasStarted ? draft.elapsedSeconds(stoppedAt) : null;
    final baseline = List<WorkoutSession>.unmodifiable(
      (history ?? HiveService.getCompletedSessions(splitId: draft.splitId))
          .where((session) => session.id != draft.id),
    );
    // Keep the stored draft intact until this single completion write succeeds.
    final completed = WorkoutToday.finalize(
      draft,
      confirmRemaining: confirmRemaining,
    ).copyWith(
      isCompleted: true,
      timerStartedAt: null,
      durationSeconds: finalDuration,
    );
    const analytics = StatisticsAnalyticsService();
    final records = analytics.sessionRecords([
      ...analytics.eligibleSessions(baseline, splitId: draft.splitId),
      completed,
    ], completed);

    await (upsert ?? HiveService.upsertSession)(completed);
    return WorkoutCompletionResult(
      session: completed,
      records: records,
      personalRecords: PRTrackingService.heaviestWeightResults(records),
    );
  }
}
