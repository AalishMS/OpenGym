import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/services/workout_completion_service.dart';
import 'package:gymapp/services/workout_timer_notification_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

void main() {
  WorkoutSession draft({
    String? id = 'draft',
    DateTime? startedAt,
    DateTime? timerStartedAt,
    int? durationSeconds = 0,
    List<gym.Set>? sets,
  }) => WorkoutSession(
    id: id,
    date: DateTime(2026, 9, 5, 10),
    planName: 'Strength',
    weekNumber: 1,
    splitId: 'split-a',
    isCompleted: false,
    startedAt: startedAt,
    timerStartedAt: timerStartedAt,
    durationSeconds: durationSeconds,
    exercises: [
      Exercise(name: 'Squat', sets: sets ?? [gym.Set(reps: 5, weight: 100)]),
    ],
  );

  test('legacy JSON defaults to completed with no misleading duration', () {
    final session = WorkoutSession.fromJson({
      'date': DateTime(2025).toIso8601String(),
      'planName': 'Legacy',
      'weekNumber': 1,
      'exercises': <Map<String, dynamic>>[],
    });
    expect(session.isCompleted, isTrue);
    expect(session.durationSeconds, isNull);
  });

  test('timer metadata survives the existing JSON sync and backup payload', () {
    final start = DateTime(2026, 9, 5, 10);
    final restored = WorkoutSession.fromJson(
      draft(
        startedAt: start,
        timerStartedAt: start.add(const Duration(minutes: 1)),
        durationSeconds: 42,
      ).toJson(),
    );
    expect(restored.isCompleted, isFalse);
    expect(restored.startedAt, start);
    expect(restored.timerStartedAt, start.add(const Duration(minutes: 1)));
    expect(restored.durationSeconds, 42);
  });

  test('the workout and its notification show the same elapsed time', () {
    final session = draft(
      startedAt: DateTime(2026, 9, 5, 10),
      timerStartedAt: DateTime(2026, 9, 5, 10, 1),
      durationSeconds: 30,
    );
    final snapshot = WorkoutTimerNotificationSnapshot.fromMap({
      'sessionId': 'draft',
      'planName': 'Strength',
      'weekNumber': 2,
      'accumulatedSeconds': 30,
      'runningSinceMillis': DateTime(2026, 9, 5, 10, 1).millisecondsSinceEpoch,
      'running': true,
      'actionRevision': 42,
    });
    expect(session.elapsedSeconds(DateTime(2026, 9, 5, 10, 2, 10)), 100);
    expect(snapshot.elapsedSeconds(DateTime(2026, 9, 5, 10, 2, 10)), 100);
  });

  test(
    'completion excludes self, writes once, and counts prescriptions',
    () async {
      final start = DateTime(2026, 9, 5, 10);
      final candidate = draft(startedAt: start, timerStartedAt: start);
      final oldSelf = candidate.copyWith(
        isCompleted: true,
        timerStartedAt: null,
      );
      final older = WorkoutSession(
        id: 'older',
        date: DateTime(2026, 8),
        planName: 'Strength',
        splitId: 'split-a',
        exercises: [
          Exercise(name: 'Squat', sets: [gym.Set(reps: 5, weight: 90)]),
        ],
      );
      var writes = 0;
      late WorkoutSession written;
      final result = await WorkoutCompletionService.complete(
        candidate,
        now: start.add(const Duration(minutes: 5)),
        history: [oldSelf, older],
        upsert: (session) async {
          writes++;
          written = session;
        },
      );
      expect(writes, 1);
      expect(written.isCompleted, isTrue);
      expect(written.timerStartedAt, isNull);
      expect(written.durationSeconds, 300);
      expect(result.personalRecords.single.previousPR, 90);
      expect(result.personalRecords.single.newPR, 100);
    },
  );

  test('a workout done without the timer is logged with no duration', () async {
    final logged = <WorkoutSession>[];
    Future<void> complete(WorkoutSession draft) =>
        WorkoutCompletionService.complete(
          draft,
          history: const [],
          upsert: (session) async => logged.add(session),
        );
    WorkoutSession untimed({required bool done}) => WorkoutSession(
      id: 'untimed',
      date: DateTime(2026, 9, 5, 10),
      planName: 'Strength',
      splitId: 'split-a',
      isCompleted: false,
      exercises: [
        Exercise(
          name: 'Squat',
          sets: [gym.Set(reps: 5, weight: 100, done: done)],
        ),
      ],
    );

    // Only opened: nothing says the lifter trained.
    await expectLater(complete(untimed(done: false)), throwsStateError);
    expect(logged, isEmpty);

    await complete(untimed(done: true));
    expect(logged.single.isCompleted, isTrue);
    expect(logged.single.durationSeconds, isNull);
    expect(logged.single.startedAt, isNull);
    expect(logged.single.exercises.single.sets.single.weight, 100);
  });

  group('records at completion', () {
    final start = DateTime(2026, 9, 5, 10);
    WorkoutSession logged(String id, DateTime date, List<gym.Set> sets) =>
        WorkoutSession(
          id: id,
          date: date,
          planName: 'Strength',
          splitId: 'split-a',
          exercises: [Exercise(name: 'Squat', sets: sets)],
        );

    Future<WorkoutCompletionResult> complete(
      List<gym.Set> sets,
      List<WorkoutSession> history,
    ) => WorkoutCompletionService.complete(
      draft(startedAt: start, timerStartedAt: start, sets: sets),
      now: start.add(const Duration(minutes: 5)),
      history: history,
      upsert: (_) async {},
    );

    test(
      'records equal the analytics records for the logged workout',
      () async {
        final history = [
          logged('older', DateTime(2026, 8), [gym.Set(reps: 8, weight: 90)]),
          // Another split's heavier squat never counts here.
          logged('other-split', DateTime(2026, 8, 2), [
            gym.Set(reps: 5, weight: 200),
          ]).copyWith(splitId: 'split-b'),
        ];
        final result = await complete([
          gym.Set(reps: 5, weight: 90),
          gym.Set(reps: 5, weight: 100),
        ], history);

        const analytics = StatisticsAnalyticsService();
        final expected = analytics.sessionRecords([
          ...history.where((s) => s.splitId == 'split-a'),
          result.session,
        ], result.session);
        Object describe(RecordAchievement r) => (
          r.type,
          r.value,
          r.previousValue,
          r.setReps,
          r.reps,
          r.exerciseIndex,
          r.setIndex,
        );
        expect(result.records.single.session, same(result.session));
        expect(
          result.records.single.achievements.map(describe),
          expected.single.achievements.map(describe),
        );
        // The legacy dialog shape is the heaviest-weight subset of the same
        // result: 100 kg, was 90 kg, set 2.
        final heaviest = result.records.single.achievements.singleWhere(
          (r) => r.type == RecordType.heaviestWeight,
        );
        expect(heaviest.setIndex, 1);
        expect(heaviest.previousValue, 90);
        expect(result.personalRecords.single.newPR, 100);
        expect(result.personalRecords.single.previousPR, 90);
        expect(result.personalRecords.single.reps, 5);
      },
    );
  });

  group('Workout screen', () {
    final hive = HiveTestHarness();
    final plan = WorkoutPlan(
      id: 'strength',
      name: 'Strength',
      exercises: [ExerciseTemplate(name: 'Squat', sets: 1)],
    );
    // The timer notification is Android-only; widget tests report Android.
    const notifications = MethodChannel(
      'com.aalishms.opengym/workout_timer_notification',
    );

    setUpAll(() async {
      await loadTestFonts();
      SharedPreferences.setMockInitialValues({});
      await Supabase.initialize(
        url: 'https://example.supabase.co',
        publishableKey: 'test-publishable-key',
      );
    });
    tearDownAll(hive.close);

    setUp(() async {
      await hive.open();
      if (!Hive.isBoxOpen(HiveService.sessionsBox)) {
        await Hive.openBox<WorkoutSession>(HiveService.sessionsBox);
      }
      await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
      await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
      await HiveService.putPlanRaw(plan.copyWith());
    });

    void workoutTest(String name, Future<void> Function(WidgetTester) body) =>
        testWidgets(name, (tester) async {
          try {
            await body(tester);
          } finally {
            await closeStorageWithFrames(tester, hive.close);
          }
        });

    Future<void> open(
      WidgetTester tester, {
      Future<Object?> Function(MethodCall)? notificationHandler,
      WorkoutSessionProvider? provider,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(tester.view.reset);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        notifications,
        notificationHandler ?? (_) async => null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          notifications,
          null,
        ),
      );
      await tester.runAsync(() => hive.prepareTraining([plan]));
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
            ChangeNotifierProvider(
              create: (_) => provider ?? WorkoutSessionProvider(),
            ),
          ],
          child: MaterialApp(
            theme: buildTheme(const Color(0xFF008D8D), Brightness.light),
            home: WorkoutScreen(plan: plan, planIndex: 0),
          ),
        ),
      );
      await pumpWithStorage(tester);
    }

    WorkoutSession oldRunning() {
      final start = DateTime.now().subtract(const Duration(minutes: 20));
      return WorkoutSession(
        id: 'old-running',
        planId: 'push',
        planName: 'Push Day',
        splitId: 'another-split',
        weekNumber: 6,
        date: start,
        startedAt: start,
        timerStartedAt: start,
        durationSeconds: 120,
        isCompleted: false,
        exercises: [
          Exercise(name: 'Bench Press', sets: [gym.Set(reps: 8, weight: 60)]),
        ],
      );
    }

    // Starting remains busy behind the confirmation, so its progress
    // indicator keeps scheduling frames until we answer.
    Future<void> waitForTimerConflict(WidgetTester tester) async {
      await pumpUntil(
        tester,
        () => find.text('Pause and start').evaluate().isNotEmpty,
        reason: 'The timer conflict confirmation did not open.',
      );
      await tester.pump(const Duration(milliseconds: 300));
    }

    workoutTest('a failed first draft write retries with its assigned ID', (
      tester,
    ) async {
      final failing = _FailFirstWriteProvider();
      await open(tester, provider: failing);
      await tester.tap(find.text('Start'));
      await pumpWithStorage(tester);
      expect(find.text('Retry'), findsOneWidget);
      expect(HiveService.getSessionById(failing.assignedId!), isNull);
      await tester.tap(find.text('Retry'));
      await pumpWithStorage(tester);
      final saved = HiveService.getSessionById(failing.assignedId!)!;
      expect(saved.exercises.single.name, 'Squat');
      expect(find.text('Retry'), findsNothing);
      await tester.tap(find.text('Start'));
      await pumpWithStorage(tester);
      expect(HiveService.getRunningSession()!.id, saved.id);
    });

    workoutTest(
      'Start applies a notification pause before checking conflicts',
      (tester) async {
        await tester.runAsync(() => HiveService.putSessionRaw(oldRunning()));
        await open(
          tester,
          notificationHandler: (call) async {
            if (call.method == 'requestPermission') return true;
            if (call.method != 'snapshot') return null;
            return {
              'sessionId': 'old-running',
              'planName': 'Push Day',
              'weekNumber': 6,
              'accumulatedSeconds': 600,
              'running': false,
              'actionRevision': DateTime.now().millisecondsSinceEpoch,
            };
          },
        );
        await tester.tap(find.text('Start'));
        await pumpWithStorage(tester);

        expect(find.text('Pause and start'), findsNothing);
        expect(find.byTooltip('Pause workout'), findsOneWidget);
        final old = HiveService.getSessionById('old-running')!;
        expect(old.isTimerRunning, isFalse);
        expect(old.durationSeconds, 600);
        expect(old.exercises.single.sets.single.weight, 60);
        expect(HiveService.getRunningSession()!.planName, plan.name);
      },
    );

    workoutTest('an old running flag can be paused without losing its sets', (
      tester,
    ) async {
      await tester.runAsync(() => HiveService.putSessionRaw(oldRunning()));
      final calls = <String>[];
      await open(
        tester,
        notificationHandler: (call) async {
          calls.add(call.method);
          return call.method == 'requestPermission' ? true : null;
        },
      );
      await tester.tap(find.text('Start'));
      await waitForTimerConflict(tester);
      expect(
        find.textContaining('Push Day (Block 1 · Week 6)'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await pumpWithStorage(tester);
      expect(HiveService.getSessionById('old-running')!.isTimerRunning, isTrue);
      expect(find.text('Start'), findsOneWidget);

      await tester.tap(find.text('Start'));
      await waitForTimerConflict(tester);
      // Preserve any newer sets that arrive while the confirmation is open.
      await tester.runAsync(
        () => HiveService.putSessionRaw(
          oldRunning().copyWith(
            exercises: [
              Exercise(
                name: 'Bench Press',
                sets: [gym.Set(reps: 9, weight: 65)],
              ),
            ],
          ),
        ),
      );
      await tester.tap(find.text('Pause and start'));
      await pumpWithStorage(tester);
      final old = HiveService.getSessionById('old-running')!;
      expect(old.isTimerRunning, isFalse);
      expect(old.isCompleted, isFalse);
      expect(old.durationSeconds, greaterThanOrEqualTo(1320));
      expect(old.exercises.single.sets.single.weight, 65);
      expect(old.exercises.single.sets.single.reps, 9);
      expect(
        HiveService.getSessions().where((s) => s.isTimerRunning),
        hasLength(1),
      );
      expect(HiveService.getRunningSession()!.planName, plan.name);
      expect(calls, containsAllInOrder(['pause', 'show']));
      expect(find.byTooltip('Pause workout'), findsOneWidget);
    });

    workoutTest('a failed pause cannot start a second running timer', (
      tester,
    ) async {
      await tester.runAsync(() => HiveService.putSessionRaw(oldRunning()));
      await open(tester, provider: _FailingPauseProvider());
      await tester.tap(find.text('Start'));
      await waitForTimerConflict(tester);
      await tester.tap(find.text('Pause and start'));
      await pumpWithStorage(tester);
      expect(find.textContaining('Could not change the timer'), findsOneWidget);
      expect(HiveService.getRunningSession()!.id, 'old-running');
      expect(
        HiveService.getSessions().where((s) => s.isTimerRunning),
        hasLength(1),
      );
      expect(find.text('Start'), findsOneWidget);
    });

    for (final change in ['sets', 'completed', 'deleted']) {
      workoutTest(
        'Start respects current draft $change changed during confirmation',
        (tester) async {
          await tester.runAsync(() => HiveService.putSessionRaw(oldRunning()));
          await open(tester);
          await tester.tap(find.text('Start'));
          await waitForTimerConflict(tester);
          final current =
              HiveService.getSessionForPlanAndWeek(plan.name, 1, null)!;
          await tester.runAsync(
            () => HiveService.putSessionRaw(
              current.copyWith(
                isCompleted: change == 'completed',
                deletedAt: change == 'deleted' ? DateTime.now() : null,
                exercises: [
                  Exercise(
                    name: 'Squat',
                    sets: [gym.Set(reps: 7, weight: 110)],
                  ),
                ],
              ),
            ),
          );
          await tester.tap(find.text('Pause and start'));
          await pumpWithStorage(tester);
          final saved = HiveService.getSessionById(current.id!)!;
          expect(saved.exercises.single.sets.single.weight, 110);
          expect(saved.isCompleted, change == 'completed');
          expect(saved.deletedAt != null, change == 'deleted');
          expect(saved.isTimerRunning, change == 'sets');
        },
      );
    }
  });
}

class _FailingPauseProvider extends WorkoutSessionProvider {
  @override
  Future<void> upsertSession(WorkoutSession session) async {
    if (session.id == 'old-running' && !session.isTimerRunning) {
      throw StateError('disk full');
    }
    await super.upsertSession(session);
  }
}

class _FailFirstWriteProvider extends WorkoutSessionProvider {
  String? assignedId;
  bool _failed = false;

  @override
  Future<void> upsertSession(WorkoutSession session) async {
    if (!_failed) {
      _failed = true;
      // The initializer assigns identity before the first write.
      assignedId = session.id;
      throw StateError('disk full');
    }
    await super.upsertSession(session);
  }
}
