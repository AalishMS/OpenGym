import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/running_timer_conflicts.dart';
import 'package:gymapp/services/workout_timer_notification_service.dart';

import 'support/hive_test_harness.dart';

/// Start's question about another workout whose timer is still saved as
/// running.
void main() {
  final harness = HiveTestHarness();

  setUp(() => harness.open());
  tearDown(() => harness.close());

  WorkoutSession draft(String id, {DateTime? runningSince, int seconds = 0}) =>
      WorkoutSession(
        id: id,
        splitId: 'split',
        planId: 'plan-$id',
        planName: 'Plan $id',
        date: DateTime(2026, 3, 1),
        exercises: const [],
        isCompleted: false,
        startedAt: DateTime(2026, 3, 1),
        timerStartedAt: runningSince,
        durationSeconds: seconds,
      );

  WorkoutTimerNotificationSnapshot notification(
    String sessionId, {
    required bool running,
    int seconds = 0,
  }) => WorkoutTimerNotificationSnapshot(
    sessionId: sessionId,
    planId: 'plan-$sessionId',
    splitId: 'split',
    planName: 'Plan $sessionId',
    weekNumber: 1,
    accumulatedSeconds: seconds,
    runningSince: running ? DateTime(2026, 3, 1) : null,
    state:
        running
            ? WorkoutTimerNotificationState.running
            : WorkoutTimerNotificationState.paused,
    actionRevision: 0,
    pendingStop: false,
  );

  RunningTimerConflicts conflicts({
    WorkoutTimerNotificationSnapshot? snapshot,
    Object? snapshotError,
  }) => RunningTimerConflicts(
    writeSession: HiveService.putSessionRaw,
    snapshot: () async {
      if (snapshotError != null) throw snapshotError;
      return snapshot;
    },
  );

  test('finds another running workout, never the current one', () async {
    await HiveService.putSessionRaw(draft('a', runningSince: DateTime.now()));
    await HiveService.putSessionRaw(draft('b'));

    final other = await conflicts().otherRunning('b', isActive: () => true);
    expect(other?.id, 'a');
    expect(await conflicts().otherRunning('a', isActive: () => true), isNull);
  });

  test('applies a pause the notification took while suspended', () async {
    await HiveService.putSessionRaw(draft('a', runningSince: DateTime.now()));

    final other = await conflicts(
      snapshot: notification('a', running: false, seconds: 95),
    ).otherRunning('b', isActive: () => true);

    expect(other, isNull);
    final saved = HiveService.getSessionById('a')!;
    expect(saved.isTimerRunning, isFalse);
    expect(saved.durationSeconds, 95);
  });

  test('a running notification or an unreadable one changes nothing', () async {
    await HiveService.putSessionRaw(draft('a', runningSince: DateTime.now()));

    expect(
      (await conflicts(
        snapshot: notification('a', running: true),
      ).otherRunning('b', isActive: () => true))?.id,
      'a',
    );
    expect(
      (await conflicts(
        snapshotError: StateError('no plugin'),
      ).otherRunning('b', isActive: () => true))?.id,
      'a',
    );
    expect(HiveService.getSessionById('a')!.isTimerRunning, isTrue);
  });

  test('stops deciding once the screen has gone', () async {
    await HiveService.putSessionRaw(draft('a', runningSince: DateTime.now()));

    final other = await conflicts(
      snapshot: notification('a', running: false, seconds: 95),
    ).otherRunning('b', isActive: () => false);

    expect(other, isNull);
    expect(HiveService.getSessionById('a')!.isTimerRunning, isTrue);
  });

  test('pause keeps the elapsed time of the latest saved copy', () async {
    final started = DateTime.now().subtract(const Duration(seconds: 30));
    final stale = draft('a', runningSince: started);
    await HiveService.putSessionRaw(stale);
    // Synced while the question was open: more time was banked.
    await HiveService.putSessionRaw(
      draft('a', runningSince: started, seconds: 600),
    );

    final paused = await conflicts().pause(stale);

    expect(paused, isNotNull);
    expect(paused!.isTimerRunning, isFalse);
    expect(paused.durationSeconds, greaterThanOrEqualTo(630));
    expect(HiveService.getSessionById('a')!.isTimerRunning, isFalse);
  });

  test('pause leaves a workout that stopped running alone', () async {
    final conflict = draft('a', runningSince: DateTime.now());
    await HiveService.putSessionRaw(draft('a', seconds: 40));

    expect(await conflicts().pause(conflict), isNull);
    expect(HiveService.getSessionById('a')!.durationSeconds, 40);
  });
}
