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

  WorkoutSession pushDraft() {
    final started = DateTime.now().subtract(const Duration(minutes: 30));
    return WorkoutSession(
      id: 'draft-push',
      planId: 'push',
      planName: 'Push',
      date: started,
      startedAt: started,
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

  /// Push with a workout begun, and Pull, in the active split.
  Future<void> seed() async {
    final plans = [
      for (final (index, name) in ['Push', 'Pull'].indexed)
        WorkoutPlan(
          id: name.toLowerCase(),
          name: name,
          position: index,
          exercises: [ExerciseTemplate(name: 'Bench Press', sets: 2)],
        ),
    ];
    await HiveService.putSessionRaw(pushDraft());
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
  void expectInOwnSplit(WorkoutSession row) {
    expect(row.splitId, _split);
    expect(row.planId, 'push');
    expect(row.trainingWeekId, _week1);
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

    Future<WorkoutController> open() async {
      await seed();
      messages = [];
      splits = SplitProvider();
      sessions = WorkoutSessionProvider(splits);
      shared = TrainingBlockProvider(splitProvider: splits);
      final workout = WorkoutController(
        plan: HiveService.getPlanById('push')!,
        destination: WorkoutDestination.week('push', _week1),
        provided: shared,
        sessions: () => sessions,
        showMessage: messages.add,
        confirmPauseOther: (_) async => true,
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
  });

  group('the screen', () {
    late SplitProvider splits;
    late TrainingBlockProvider shared;

    /// Opens Push from a page under it, sets the first weight to 80 and
    /// marks the set done, then changes the split with a page over the
    /// workout, as the Coach is, and comes back.
    Future<void> openAndChangeSplit(WidgetTester tester) async {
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
      var applied = false;
      unawaited(applyNewSplit(splits).whenComplete(() => applied = true));
      await pumpUntil(
        tester,
        () => applied,
        reason: 'The new split was never applied.',
      );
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

    testWidgets('shows the same workout, logs into it and leaves', (
      tester,
    ) async {
      await run(tester, () async {
        await openAndChangeSplit(tester);
        expect(find.text('80'), findsOneWidget);
        // The clock runs, so the week bar alone says where the workout is.
        expect(find.text('Block 1'), findsOneWidget);
        expect(find.text('Week 1'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('set-done-1')).first);
        await pumpWithStorage(tester);
        expect(stored().exercises.single.sets.last.done, isTrue);
        await tester.tap(find.text('Add set').first);
        await pumpWithStorage(tester);
        expect(weights(stored()), [80, 60, 60]);
        expectInOwnSplit(stored());
        await tester.tap(find.byTooltip('Back'));
        await pumpWithStorage(tester);
        expect(find.byType(WorkoutScreen), findsNothing);
        expect(find.text('Home page'), findsOneWidget);
        expect(HiveService.getAllSessionsRaw(), hasLength(1));
      });
    });
  });
}
