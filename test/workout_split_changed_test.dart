import 'dart:async';

import 'package:flutter/material.dart' hide Split;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/coach_proposal.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/navigation/workout_destination.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/providers/training_block_provider.dart';
import 'package:gymapp/providers/workout_controller.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/screens/workout_summary_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/tutorial_preferences.dart';
import 'package:gymapp/utils/training_block_identity.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

const _split = 'test-split';
final _week1 = legacyTrainingWeekId(_split, 1);

/// The active split changes under an open workout, as applying a new split
/// from the Coach does, or a sync. The workout stays in its own split.
void main() {
  final harness = HiveTestHarness();
  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({
      TutorialPreferences.setDoneGuideKey: false,
    });
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(
            'com.aalishms.opengym/workout_timer_notification',
          ),
          (_) async => null,
        );
  });
  setUp(() => harness.open(includeSplits: true));

  WorkoutSession draftOf(String planId, String name, {bool running = false}) {
    final started = DateTime.now().subtract(const Duration(minutes: 30));
    return WorkoutSession(
      id: 'draft-$planId',
      planId: planId,
      planName: name,
      date: started,
      startedAt: started,
      timerStartedAt: running ? started : null,
      durationSeconds: 600,
      isCompleted: false,
      exercises: [
        Exercise(
          name: 'Bench Press',
          sets: [
            for (var i = 0; i < 2; i++)
              gym.Set(weight: 60, reps: 5, done: false),
          ],
        ),
      ],
    );
  }

  /// Push with a workout begun, and Pull, in the active split. With
  /// [pullRunning], Pull has a workout too, with its clock running.
  Future<void> seed({bool pullRunning = false}) async {
    final plans = [
      for (final (index, name) in ['Push', 'Pull'].indexed)
        WorkoutPlan(
          id: name.toLowerCase(),
          name: name,
          position: index,
          exercises: [ExerciseTemplate(name: 'Bench Press', sets: 2)],
        ),
    ];
    await HiveService.putSessionRaw(draftOf('push', 'Push'));
    if (pullRunning) {
      await HiveService.putSessionRaw(draftOf('pull', 'Pull', running: true));
    }
    await harness.prepareTraining(plans);
  }

  WorkoutSession stored() => HiveService.getSessionById('draft-push')!;
  List<double> weights(WorkoutSession s) => [
    for (final set in s.exercises.single.sets) set.weight,
  ];

  Future<void> applyNewSplit(SplitProvider splits) => splits.applyCoachProposal(
    ValidatedProposal(
      target: CoachTarget.newSplit,
      newSplitName: 'Upper lower',
      plans: [
        for (final name in ['Upper', 'Lower'])
          CoachPlan(
            existing: null,
            name: name,
            exercises: [
              CoachExercise(
                name: 'Squat',
                sets: const [CoachSet(reps: 5, kg: 100)],
              ),
            ],
          ),
      ],
      removedPlans: const [],
      snapshot: CoachSnapshot(
        splitId: _split,
        splitName: splits.activeSplit!.name,
        plans: HiveService.getPlans(splitId: _split),
        splitNames: [for (final split in splits.splits) split.name],
        maxSplits: SplitProvider.maxSplits,
        customExercises: const [],
      ),
    ),
  );

  /// Every row of the workout's split, and nothing of the workout elsewhere.
  void expectInOwnSplit(WorkoutSession row, {String? week}) {
    expect(row.splitId, _split);
    expect(row.planId, 'push');
    expect(row.trainingWeekId, week ?? _week1);
    expect(
      HiveService.getAllSessionsRaw().where((s) => s.splitId != _split),
      isEmpty,
    );
    expect(
      () => HiveService.readTrainingGraph(ownerId: null).validate(),
      returnsNormally,
    );
  }

  group('the workout', () {
    tearDown(harness.close);
    late SplitProvider splits;
    late WorkoutSessionProvider sessions;
    late TrainingBlockProvider shared;
    late List<String> messages;
    late Future<void> Function() whileAsking;

    Future<WorkoutController> open({bool pullRunning = false}) async {
      await seed(pullRunning: pullRunning);
      messages = [];
      whileAsking = () async {};
      splits = SplitProvider();
      sessions = WorkoutSessionProvider(splits);
      shared = TrainingBlockProvider(splitProvider: splits);
      final workout = WorkoutController(
        plan: HiveService.getPlanById('push')!,
        destination: WorkoutDestination.week('push', _week1),
        provided: shared,
        sessions: () => sessions,
        showMessage: messages.add,
        confirmPauseOther: (_) async {
          await whileAsking();
          return true;
        },
      );
      addTearDown(() {
        workout.dispose();
        shared.dispose();
        sessions.dispose();
        splits.dispose();
      });
      expect(workout.training, same(shared));
      return workout;
    }

    void expectLeft(WorkoutController workout) {
      expect(splits.activeSplitId, isNot(_split));
      expect(shared.splitId, splits.activeSplitId);
      expect(workout.training.splitId, _split);
      expect(workout.currentWeek, _week1);
      expect(workout.weeks.map((id) => workout.weekById[id]!.splitId).toSet(), {
        _split,
      });
      expect(workout.progress?.planId, 'push');
    }

    test('keeps its sets, and logs more into the same row', () async {
      final workout = await open();
      workout.changeSetValues(0, 0, 80, 5);
      expect(await workout.autoSave(), isTrue);
      await applyNewSplit(splits);
      expectLeft(workout);
      expect(weights(workout.currentSession()), [80, 60]);
      workout.changeSetValues(0, 1, 85, 5);
      workout.toggleSet(0, 1, true);
      await workout.pendingSave;
      expect(weights(stored()), [80, 85]);
      expect(stored().exercises.single.sets.last.done, isTrue);
      expect(HiveService.getAllSessionsRaw(), hasLength(1));
      expectInOwnSplit(stored());
      expect(messages, isEmpty);
    });

    test('keeps edits not yet saved, and saves them in its split', () async {
      final workout = await open();
      workout.changeSetValues(0, 0, 80, 5);
      await applyNewSplit(splits);
      expect(workout.hasUnsavedChanges, isTrue);
      expectLeft(workout);
      expect(weights(workout.currentSession()), [80, 60]);
      expect(weights(stored()), [60, 60]);
      expect(await workout.autoSave(), isTrue);
      expect(weights(stored()), [80, 60]);
      expectInOwnSplit(stored());
      expect(workout.weekById, same(workout.training.weekById));
    });

    test('a save in flight lands in its split', () async {
      final workout = await open();
      await applyNewSplit(splits);
      final other = splits.activeSplitId!;
      await splits.setActiveSplit(_split);
      expect(workout.training, same(shared));
      // Stored but not loaded yet, so the change arrives with the save's own
      // write, before the save ends.
      await HiveService.setActiveSplit(null, other);
      var savingThen = false;
      void change() {
        sessions.removeListener(change);
        savingThen = workout.isSaving;
        splits.loadSplits();
      }

      sessions.addListener(change);
      workout.changeSetValues(0, 0, 90, 5);
      expect(await workout.autoSave(), isTrue);
      expect(savingThen, isTrue);
      expectLeft(workout);
      expect(weights(stored()), [90, 60]);
      expectInOwnSplit(stored());
      expect(workout.weekById, same(workout.training.weekById));
    });

    test('the clock starts in its split when the split changes while '
        'another clock is being asked about', () async {
      final workout = await open(pullRunning: true);
      whileAsking = () => applyNewSplit(splits);
      await workout.toggleTimer();
      expectLeft(workout);
      expect(stored().isTimerRunning, isTrue);
      expect(HiveService.getSessionById('draft-pull')!.isTimerRunning, isFalse);
      expect(HiveService.getSessionById('draft-pull')!.splitId, _split);
      expectInOwnSplit(stored());
      await workout.toggleTimer();
      expect(stored().isTimerRunning, isFalse);
      expect(messages, isEmpty);
    });

    test('finishes and moves on in its split', () async {
      final workout = await open();
      final next = legacyTrainingWeekId(_split, 2);
      await applyNewSplit(splits);
      final result = await workout.complete(
        workout.currentSession(),
        confirmRemaining: true,
      );
      expect(result!.session.isCompleted, isTrue);
      expect(result.progressPending, isFalse);
      expectInOwnSplit(stored());
      expect(workout.currentWeek, _week1);
      final progress = HiveService.progressForPlan(_split, 'push')!;
      expect(progress.activeWeekId, next);
      expect(workout.progress!.activeWeekId, next);
      // Only this plan moved.
      expect(HiveService.progressForPlan(_split, 'pull')!.activeWeekId, _week1);
      await workout.selectWeek(next);
      expect(workout.currentWeek, next);
      expect(workout.currentSession().trainingWeekId, next);
      expect(workout.currentSession().splitId, _split);
      expect(workout.previousFor('Bench Press'), hasLength(2));
    });

    test('shares the store again once its split is back', () async {
      final workout = await open();
      await applyNewSplit(splits);
      final own = workout.training;
      expect(own, isNot(same(shared)));
      // More news of the other split changes nothing here.
      shared.reload();
      expect(workout.training, same(own));
      workout.changeSetValues(0, 0, 80, 5);
      await splits.setActiveSplit(_split);
      expect(workout.training, same(shared));
      expect(workout.hasUnsavedChanges, isTrue);
      expect(await workout.autoSave(), isTrue);
      expect(weights(stored()), [80, 60]);
      expectInOwnSplit(stored());
      expect(workout.weekById, same(shared.weekById));
    });
  });

  group('the screen', () {
    late SplitProvider splits;
    late TrainingBlockProvider shared;

    /// Pumps until [work], a longer run of storage writes, is done. Giving up
    /// on it early would close the boxes under it and leave its journal to the
    /// next test, so the limit is far past what a busy machine needs.
    Future<void> finish(WidgetTester tester, Future<void> work) async {
      var done = false;
      unawaited(work.whenComplete(() => done = true));
      final waited = Stopwatch()..start();
      while (!done && waited.elapsed < const Duration(seconds: 60)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(done, isTrue);
      await pumpWithStorage(tester);
    }

    /// Opens Push from a page under it, sets the first weight to 80 and
    /// marks the set done, then changes the split with a page over the
    /// workout, as the Coach is, and comes back.
    Future<void> openAndChangeSplit(
      WidgetTester tester, {
      bool warm = true,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(600, 900);
      addTearDown(tester.view.reset);
      await tester.runAsync(seed);
      splits = SplitProvider();
      shared = TrainingBlockProvider(splitProvider: splits);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: splits),
            ChangeNotifierProvider(create: (_) => WorkoutPlanProvider(splits)),
            ChangeNotifierProvider(
              create: (_) => WorkoutSessionProvider(splits),
            ),
            ChangeNotifierProvider.value(value: shared),
          ],
          child: MaterialApp(
            navigatorKey: navigator,
            home: const Scaffold(body: Text('Home page')),
          ),
        ),
      );
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder:
                (_) => WorkoutScreen(
                  plan: HiveService.getPlanById('push')!,
                  planIndex: 0,
                  destination: WorkoutDestination.week('push', _week1),
                ),
          ),
        ),
      );
      await pumpWithStorage(tester);
      if (warm) {
        // Pull's page is built beside it.
        await tester.pump(const Duration(seconds: 1));
        await pumpWithStorage(tester);
      }
      await tester.tap(find.bySemanticsLabel('Set 1 Kg').first);
      await tester.pumpAndSettle();
      for (final key in ['8', '0']) {
        await tester.tap(find.text(key).last);
        await tester.pump();
      }
      await tester.tap(find.bySemanticsLabel('Close keypad'));
      await pumpWithStorage(tester);
      expect(weights(stored()), [80, 60]);

      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Coach page')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await finish(tester, applyNewSplit(splits));
      expect(splits.activeSplitId, isNot(_split));
      navigator.currentState!.pop();
      await pumpWithStorage(tester);
      await tester.pump(const Duration(seconds: 1));
      await pumpWithStorage(tester);
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.byType(WorkoutScreen), findsOneWidget);
    }

    Future<void> run(WidgetTester tester, Future<void> Function() body) async {
      try {
        await body();
        expect(tester.takeException(), isNull);
        expect(find.byType(ErrorWidget), findsNothing);
      } finally {
        await closeStorageWithFrames(tester, harness.close);
        shared.dispose();
        splits.dispose();
      }
    }

    testWidgets('shows the workout, logs without reading the history, and '
        'leaves', (tester) async {
      await run(tester, () async {
        await openAndChangeSplit(tester);
        expect(find.text('80'), findsOneWidget);
        expect(find.text('Block 1 · Week 1'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('set-done-1')).first);
        await pumpWithStorage(tester);
        expect(stored().exercises.single.sets.last.done, isTrue);
        await tester.pump(const Duration(seconds: 1));
        await pumpWithStorage(tester);
        final scans = HiveService.sessionScans;
        await tester.tap(find.text('Add set').first);
        await pumpWithStorage(tester);
        await tester.pump(const Duration(seconds: 1));
        await pumpWithStorage(tester);
        expect(HiveService.sessionScans, scans);
        expect(weights(stored()), [80, 60, 60]);
        expectInOwnSplit(stored());
        await tester.tap(find.byTooltip('Back'));
        await pumpWithStorage(tester);
        expect(find.byType(WorkoutScreen), findsNothing);
        expect(find.text('Home page'), findsOneWidget);
        expect(HiveService.getAllSessionsRaw(), hasLength(1));
      });
    });

    testWidgets('finishes the workout and moves to its next week', (
      tester,
    ) async {
      await run(tester, () async {
        await openAndChangeSplit(tester);
        await tester.tap(find.byKey(const ValueKey('finish-workout')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('finish-log')));
        await pumpWithStorage(tester);
        expect(find.byType(WorkoutSummaryScreen), findsOneWidget);
        expect(stored().isCompleted, isTrue);
        expectInOwnSplit(stored());
        await tester.tap(find.byKey(const ValueKey('summary-done')));
        await pumpWithStorage(tester);
        await tester.tap(find.text('Week 2').first);
        await pumpWithStorage(tester);
        expect(find.text('Block 1 · Week 2'), findsOneWidget);
        await tester.tap(find.byTooltip('Back'));
        await pumpWithStorage(tester);
        expect(find.text('Home page'), findsOneWidget);
      });
    });

    for (final warm in [true, false]) {
      testWidgets("keeps its own split's plans in the tabs, "
          '${warm ? 'built before' : 'built after'} the change', (
        tester,
      ) async {
        await run(tester, () async {
          await openAndChangeSplit(tester, warm: warm);
          expect(find.text('Upper'), findsNothing);
          await tester.tap(find.text('Pull').first);
          await pumpWithStorage(tester);
          await tester.tap(
            find.byKey(const ValueKey('set-done-0')).hitTestable(),
          );
          await pumpWithStorage(tester);
          await tester.tap(find.text('Push').first);
          await pumpWithStorage(tester);
          expect(find.text('80').hitTestable(), findsOneWidget);
        });
      });
    }

    testWidgets('goes on when its split becomes the active one again', (
      tester,
    ) async {
      await run(tester, () async {
        await openAndChangeSplit(tester);
        await finish(tester, splits.setActiveSplit(_split));
        await tester.tap(find.text('Add set').first);
        await pumpWithStorage(tester);
        expect(weights(stored()), [80, 60, 60]);
        expect(shared.sessionById['draft-push'], same(stored()));
        expectInOwnSplit(stored());
      });
    });
  });
}
