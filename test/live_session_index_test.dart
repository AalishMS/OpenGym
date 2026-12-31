import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/live_session_index.dart';
import 'package:hive_ce/hive_ce.dart';

import 'support/hive_test_harness.dart';

void main() {
  final harness = HiveTestHarness();
  setUp(() => harness.open());
  tearDown(() => harness.close());

  WorkoutSession draft(
    String id, {
    required DateTime startedAt,
    DateTime? timerStartedAt,
    int seconds = 600,
  }) => WorkoutSession(
    id: id,
    planId: 'plan-$id',
    planName: 'Push',
    date: startedAt,
    isCompleted: false,
    startedAt: startedAt,
    timerStartedAt: timerStartedAt,
    durationSeconds: seconds,
    exercises: const [],
  );

  Future<void> put(WidgetTester tester, WorkoutSession session) =>
      tester.runAsync(
        () => Hive.box<WorkoutSession>(
          HiveService.sessionsBox,
        ).put(session.id, session),
      );

  testWidgets('a paused workout stops being live after the pause window, '
      'with no write to say so', (tester) async {
    var now = DateTime(2026, 9, 6, 20, 30);
    final index = LiveSessionIndex(
      Hive.box<WorkoutSession>(HiveService.sessionsBox),
      now: () => now,
    );
    addTearDown(index.dispose);
    var notified = 0;
    index.addListener(() => notified++);

    await put(tester, draft('paused', startedAt: DateTime(2026, 9, 6, 20)));
    await tester.pump();
    expect(index.live?.id, 'paused');
    expect(index.ref.value?.id, 'paused');
    final afterWrite = notified;

    // Overnight: the app is alive, nothing was written.
    now = DateTime(2026, 9, 7, 9, 30);
    await tester.pump(const Duration(hours: 13, minutes: 30));

    expect(index.live, isNull);
    expect(index.ref.value, isNull, reason: 'Home must not show In progress');
    expect(notified, greaterThan(afterWrite), reason: 'the strip hears too');
  });

  testWidgets('a running timer never expires, and a paused one waits out its '
      'window', (tester) async {
    var now = DateTime(2026, 9, 6, 20, 30);
    final index = LiveSessionIndex(
      Hive.box<WorkoutSession>(HiveService.sessionsBox),
      now: () => now,
    );
    addTearDown(index.dispose);
    final started = DateTime(2026, 9, 6, 20);

    await put(
      tester,
      draft('running', startedAt: started, timerStartedAt: started),
    );
    await tester.pump();
    now = DateTime(2026, 9, 8);
    await tester.pump(const Duration(days: 2));
    expect(index.live?.id, 'running');

    // Paused 11 hours in: still live, until the 12th hour.
    await put(tester, draft('running', startedAt: started));
    await tester.pump();
    now = started.add(const Duration(hours: 11));
    await tester.pump(const Duration(hours: 11));
    expect(index.live?.id, 'running');
    now = started.add(const Duration(hours: 12, minutes: 1));
    await tester.pump(const Duration(hours: 1, minutes: 1));
    expect(index.live, isNull);
    expect(index.ref.value, isNull);
  });

  testWidgets('a workout logged without its timer is underway, not live', (
    tester,
  ) async {
    var now = DateTime(2026, 9, 6, 20, 30);
    final index = LiveSessionIndex(
      Hive.box<WorkoutSession>(HiveService.sessionsBox),
      now: () => now,
    );
    addTearDown(index.dispose);
    WorkoutSession untimed(String id, {required bool done, int hoursAgo = 0}) =>
        WorkoutSession(
          id: id,
          planId: 'plan-$id',
          planName: 'Push',
          date: now,
          isCompleted: false,
          updatedAt: now.subtract(Duration(hours: hoursAgo)),
          exercises: [
            Exercise(
              name: 'Bench Press',
              sets: [
                gym.Set(reps: 5, weight: 60, done: done),
                gym.Set(reps: 5, weight: 60, done: false),
              ],
            ),
          ],
        );

    // Opened, with nothing done: only looked at.
    await put(tester, untimed('looked-at', done: false));
    // Left behind yesterday.
    await put(tester, untimed('stale', done: true, hoursAgo: 20));
    await tester.pump();
    expect(index.underway, isNull);

    await put(tester, untimed('earlier', done: true, hoursAgo: 2));
    await put(tester, untimed('now', done: true));
    await tester.pump();
    expect(index.underway?.id, 'now');
    expect(index.live, isNull, reason: 'the resume strip follows timers only');
    expect(index.ref.value?.id, 'now', reason: 'Home offers to resume it');

    // Overnight, with nothing written.
    now = now.add(const Duration(hours: 13));
    await tester.pump(const Duration(hours: 13));
    expect(index.ref.value, isNull, reason: 'Home must not show In progress');

    await put(tester, draft('timed', startedAt: now, timerStartedAt: now));
    await tester.pump();
    expect(index.underway?.id, 'timed');
  });
}
