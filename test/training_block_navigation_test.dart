import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym_set;
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/split.dart' as gym;
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/navigation/workout_destination.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/block_program.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/workout_progression_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/workout/exercise_card.dart';
import 'package:gymapp/widgets/workout/training_block_dialogs.dart';
import 'package:gymapp/widgets/workout/training_block_strip.dart';
import 'package:gymapp/widgets/workout/workout_header.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

/// Block forms are bottom sheets that scroll on the 800×600 test screen, so a
/// control near the bottom (Delete block) is scrolled into view before the tap.
Future<void> tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
}

void main() {
  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });
  final now = DateTime(2026);
  final strengthBlock = TrainingBlock(
    id: 'b',
    splitId: 's',
    name: 'A very long block name for strength work',
    position: 0,
    createdAt: now,
  );

  testWidgets(
    'create validates values and retries the same form after persistence failure',
    (tester) async {
      var attempts = 0;
      final values = <(String, int)>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder:
                (context) => Scaffold(
                  body: TextButton(
                    onPressed:
                        () => TrainingBlockDialogs.create(
                          context,
                          onSave: (name, count) async {
                            values.add((name, count));
                            attempts++;
                            if (attempts == 1) throw StateError('disk');
                            return strengthBlock;
                          },
                        ),
                    child: const Text('Create block'),
                  ),
                ),
          ),
        ),
      );
      await tester.tap(find.text('Create block'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(attempts, 0);
      await tester.enterText(find.bySemanticsLabel('Block name'), ' Strength ');
      await tester.enterText(find.bySemanticsLabel('Weeks'), '53');
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(attempts, 0);
      await tester.enterText(find.bySemanticsLabel('Weeks'), '4');
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(find.text('Could not save. Try again.'), findsOneWidget);
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(values, [('Strength', 4), ('Strength', 4)]);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
  testWidgets('the week strip fits a small phone at large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(const Color(0xFF008D8D), Brightness.light),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(2.4),
          ),
          child: Scaffold(
            bottomNavigationBar: TrainingBlockStrip(
              blocks: [strengthBlock],
              weeksByBlock: {
                'b': [
                  for (var number = 1; number <= 52; number++)
                    TrainingWeek(
                      id: 'w$number',
                      splitId: 's',
                      blockId: 'b',
                      number: number,
                      createdAt: now,
                    ),
                ],
              },
              selectedWeekId: 'w1',
              onSelectWeek: (_) {},
              onSelectBlock: (_) {},
              onEditBlock: (_) {},
              onReorderBlocks: () {},
              onCreateBlock: () {},
              onAddWeek: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  group('workout location', () {
    final storage = HiveTestHarness();
    late WorkoutPlan plan;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await storage.open(includeSplits: true);
      await HiveService.putSplitRaw(
        gym.Split(id: 's', name: 'Training', createdAt: now),
      );
      plan = WorkoutPlan(
        id: 'p',
        splitId: 's',
        name: 'Push',
        exercises: [
          ExerciseTemplate(
            name: 'Squat',
            sets: 1,
            setTargets: [SetTemplate(reps: 5, weight: 60)],
          ),
        ],
      );
      await HiveService.putPlanRaw(plan);
    });

    /// A started, unfinished Push workout in week [weekId].
    WorkoutSession draft(String id, String weekId) => WorkoutSession(
      id: id,
      splitId: 's',
      planId: 'p',
      planName: 'Push',
      trainingWeekId: weekId,
      date: now,
      isCompleted: false,
      startedAt: now,
      durationSeconds: 60,
      exercises: [
        Exercise(name: 'Squat', sets: [gym_set.Set(reps: 5, weight: 60)]),
      ],
    );
    void locationTest(String name, Future<void> Function(WidgetTester) body) =>
        testWidgets(name, (tester) async {
          try {
            await body(tester);
          } finally {
            await closeStorageWithFrames(tester, storage.close);
          }
        });
    Future<void> open(
      WidgetTester tester, {
      WorkoutSession? exact,
      WorkoutSessionProvider? sessionProvider,
    }) async {
      await tester.runAsync(
        () => TrainingBlockMigration().normalize(ownerId: null),
      );
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
            ChangeNotifierProvider<WorkoutSessionProvider>.value(
              value: sessionProvider ?? WorkoutSessionProvider(),
            ),
          ],
          child: MaterialApp(
            theme: buildTheme(const Color(0xFF008D8D), Brightness.light),
            home: WorkoutScreen(
              plan: plan,
              planIndex: 0,
              destination:
                  exact == null ? null : WorkoutDestination.session(exact.id!),
            ),
          ),
        ),
      );
      await pumpWithStorage(tester);
    }

    Future<void> finishWorkout(WidgetTester tester) async {
      const notifications = MethodChannel(
        'com.aalishms.opengym/workout_timer_notification',
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        notifications,
        (_) async => null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          notifications,
          null,
        ),
      );
      await tester.tap(find.byTooltip('Finish workout'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('finish-log')));
      // Logging opens the summary over the workout; Done returns to it.
      final done = find.byKey(const ValueKey('summary-done'));
      await pumpUntil(tester, () => done.evaluate().isNotEmpty);
      await pumpWithStorage(tester);
      await tester.tap(done);
      await tester.pumpAndSettle();
      await pumpUntil(
        tester,
        () =>
            tester
                .widget<TrainingBlockStrip>(find.byType(TrainingBlockStrip))
                .enabled,
      );
      await pumpWithStorage(tester);
    }

    locationTest(
      'logging reveals the next week without reopening the workout',
      (tester) async {
        final first = await tester.runAsync(() async {
          final repo = TrainingBlockRepository(ownerId: () => null);
          final block = await repo.createBlock(
            splitId: 's',
            name: 'Build',
            weekCount: 2,
          );
          await TrainingBlockMigration().normalize(ownerId: null);
          final week = repo.weeksForBlock('s', block.id).single;
          await HiveService.putSessionRaw(draft('in-screen', week.id));
          return week;
        });
        await open(tester);
        await finishWorkout(tester);

        final progress = HiveService.progressForPlan('s', 'p')!;
        expect(progress.activeWeekId, isNot(first!.id));
        expect(HiveService.getSessionById('in-screen')!.isCompleted, isTrue);
        expect(find.text('Build · Week 1'), findsOneWidget);
        final next = find.byKey(
          ValueKey('training-week-${progress.activeWeekId}'),
        );
        expect(next, findsOneWidget);
        await tester.tap(next);
        await pumpUntil(
          tester,
          () => find.text('Build · Week 2').evaluate().isNotEmpty,
        );
        await pumpWithStorage(tester);
        expect(find.bySemanticsLabel('Start workout'), findsOneWidget);
        expect(HiveService.getAllSessionsRaw(), hasLength(1));
        expect(tester.takeException(), isNull);
      },
    );

    locationTest('plus adds and selects a week after logging the final week', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await TrainingBlockMigration().normalize(ownerId: null);
        final progress = HiveService.progressForPlan('s', 'p')!;
        await HiveService.putSessionRaw(
          draft('final-week', progress.activeWeekId),
        );
      });
      await open(tester);
      await finishWorkout(tester);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Choose next week'), findsOneWidget);
      final add = find.ancestor(
        of: find.byTooltip('Add week'),
        matching: find.byType(IconButton),
      );
      expect(tester.widget<IconButton>(add).onPressed, isNotNull);
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      await tester.tap(find.text('Add week'));
      await pumpUntil(
        tester,
        () => find.text('Block 1 · Week 2').evaluate().isNotEmpty,
      );
      await pumpWithStorage(tester);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Week 2'), findsOneWidget);
      expect(HiveService.progressForPlan('s', 'p')!.state, 'ready');
      expect(HiveService.getAllTrainingBlocksRaw().single.plannedWeekCount, 2);
      expect(HiveService.getAllSessionsRaw(), hasLength(1));
      expect(tester.takeException(), isNull);
    });

    locationTest(
      'Push reveals Week 2 while Pull shows only Week 1 after reopening',
      (tester) async {
        final weekId = await tester.runAsync(() async {
          final repo = TrainingBlockRepository(ownerId: () => null);
          final block = await repo.createBlock(
            splitId: 's',
            name: 'Build',
            weekCount: 4,
          );
          await HiveService.putPlanRaw(plan.copyWith(id: 'pull', name: 'Pull'));
          await TrainingBlockMigration().normalize(ownerId: null);
          final first = repo.weeksForBlock('s', block.id).single;
          await HiveService.putSessionRaw(draft('push-done', first.id));
          await WorkoutProgressionService(
            ownerId: () => null,
          ).complete('push-done');
          return repo.weeksForBlock('s', block.id).last.id;
        });
        int shownWeek() =>
            tester.widget<WorkoutWeekTitle>(find.byType(WorkoutWeekTitle)).week;
        await open(tester);
        expect(find.byKey(ValueKey('training-week-$weekId')), findsOneWidget);
        expect(shownWeek(), 2);
        await tester.pumpWidget(const SizedBox());
        plan = HiveService.getPlanById('pull')!;
        await open(tester);
        expect(shownWeek(), 1);
        expect(find.byKey(ValueKey('training-week-$weekId')), findsNothing);
        expect(HiveService.getAllSessionsRaw(), hasLength(1));
        expect(tester.takeException(), isNull);
      },
    );

    locationTest('holding a week tab deletes that week for this workout only', (
      tester,
    ) async {
      final ids = await tester.runAsync(() async {
        final repo = TrainingBlockRepository(ownerId: () => null);
        final block = await repo.createBlock(
          splitId: 's',
          name: 'Build',
          weekCount: 4,
        );
        await TrainingBlockMigration().normalize(ownerId: null);
        final first = repo.weeksForBlock('s', block.id).single;
        await HiveService.putSessionRaw(draft('push-done', first.id));
        await WorkoutProgressionService(
          ownerId: () => null,
        ).complete('push-done');
        return [first.id, repo.weeksForBlock('s', block.id).last.id];
      });
      await open(tester);
      expect(find.text('Build · Week 2'), findsOneWidget);

      await tester.longPress(find.byKey(ValueKey('training-week-${ids![0]}')));
      await tester.pumpAndSettle();
      expect(find.text('Build'), findsWidgets);
      await tester.tap(find.text('Delete week'));
      await tester.pumpAndSettle();
      expect(find.text('Delete week?'), findsOneWidget);
      await tester.tap(find.text('Delete'));
      await pumpWithStorage(tester);

      expect(HiveService.getSessionById('push-done')!.deletedAt, isNotNull);
      expect(find.byKey(ValueKey('training-week-${ids[0]}')), findsNothing);
      expect(find.text('Build · Week 2'), findsOneWidget);
      final progress = HiveService.progressForPlan('s', 'p')!;
      expect(progress.activeWeekId, ids[1]);
      expect(progress.availableWeekIds, [ids[1]]);
      // The shared week row stays for the split's other workouts.
      expect(HiveService.getTrainingWeekById(ids[0])!.deletedAt, isNull);

      await tester.longPress(find.byKey(ValueKey('training-week-${ids[1]}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete week'));
      await pumpWithStorage(tester);
      expect(find.text("You can't delete the only week."), findsOneWidget);
      expect(find.byKey(ValueKey('training-week-${ids[1]}')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    locationTest(
      'block switching remembers reached weeks and cannot append while browsing',
      (tester) async {
        final ids = await tester.runAsync(() async {
          await TrainingBlockMigration().normalize(ownerId: null);
          final repo = TrainingBlockRepository(ownerId: () => null);
          final first = repo.blocksForSplit('s').single;
          final secondWeek = await repo.appendWeek('s', first.id);
          final other = await repo.createBlock(
            splitId: 's',
            name: 'Strength',
            weekCount: 3,
          );
          await repo.appendWeek('s', other.id);
          await repo.appendWeek('s', other.id);
          final p = HiveService.progressForPlan('s', 'p')!;
          await HiveService.putWorkoutProgressRaw(
            p.copyWith(
              availableWeekIds:
                  HiveService.getAllTrainingWeeksRaw()
                      .map((w) => w.id)
                      .toList(),
            ),
          );
          return [first.id, secondWeek.id, other.id];
        });
        await open(tester);
        final progress = HiveService.getAllWorkoutProgressRaw().single;
        await tester.tap(find.byKey(ValueKey('training-week-${ids![1]}')));
        await pumpWithStorage(tester);
        await tester.tap(find.text('Block 1'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Strength'));
        await pumpWithStorage(tester);
        expect(find.text('Strength · Week 1'), findsOneWidget);
        await tester.tap(find.text('Week 3'));
        await pumpWithStorage(tester);
        await tester.tap(find.text('Strength'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Block 1'));
        await pumpWithStorage(tester);
        expect(find.text('Block 1 · Week 2'), findsOneWidget);
        await tester.tap(find.text('Block 1'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Strength'));
        await pumpWithStorage(tester);
        expect(find.text('Strength · Week 3'), findsOneWidget);
        // Mid-block, the plus explains how weeks unlock instead of adding one,
        // and offers a way back to the week being trained.
        await tester.tap(find.byTooltip('Add week'));
        await tester.pump();
        expect(find.textContaining('to unlock Week'), findsOneWidget);
        expect(find.byType(SnackBarAction), findsOneWidget);
        expect(find.text('Strength · Week 3'), findsOneWidget);
        final repo = TrainingBlockRepository(ownerId: () => null);
        expect(repo.weeksForBlock('s', ids[0]), hasLength(2));
        expect(repo.weeksForBlock('s', ids[2]), hasLength(3));
        expect(
          HiveService.getAllWorkoutProgressRaw().single.activeWeekId,
          progress.activeWeekId,
        );
        expect(HiveService.getAllSessionsRaw(), isEmpty);
      },
    );

    locationTest(
      'popup creates and selects a block, renames it, and reorders without losing its week',
      (tester) async {
        await open(tester);
        Future<void> choose(String blockName, String action) async {
          await tester.tap(find.text(blockName));
          await tester.pumpAndSettle();
          await tester.tap(find.text(action));
          await tester.pumpAndSettle();
        }

        await choose('Block 1', 'Create block');
        await tester.enterText(find.bySemanticsLabel('Block name'), 'Strength');
        await tester.enterText(find.bySemanticsLabel('Weeks'), '3');
        await tester.tap(find.text('Create'));
        await pumpWithStorage(tester);
        expect(find.text('Strength · Week 1'), findsOneWidget);
        await choose('Strength', 'Edit block');
        await tester.enterText(find.bySemanticsLabel('Block name'), 'Power');
        await tester.tap(find.text('Save'));
        await pumpWithStorage(tester);
        expect(find.text('Power · Week 1'), findsOneWidget);
        expect(find.text('Week 2'), findsNothing);
        await choose('Power', 'Reorder blocks');
        await tester.tap(find.byTooltip('Move Power up'));
        await tester.pump();
        await tester.tap(find.text('Save'));
        await pumpWithStorage(tester);
        expect(HiveService.blocksForSplit('s').first.name, 'Power');
        expect(find.text('Power · Week 1'), findsOneWidget);
        for (final action in ['Create block', 'Edit block', 'Reorder blocks']) {
          await choose('Power', action);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(find.text('Power · Week 1'), findsOneWidget);
        }
        expect(HiveService.getAllTrainingBlocksRaw(), hasLength(2));
        expect(HiveService.getAllSessionsRaw(), isEmpty);
      },
    );

    Future<void> openBlockMenuAction(
      WidgetTester tester,
      String blockName,
      String action,
    ) async {
      await tester.tap(find.text(blockName));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
    }

    locationTest(
      'program, review and repeat a block without advancing progress',
      (tester) async {
        await open(tester);
        final initial = HiveService.progressForPlan('s', 'p')!;
        final block = HiveService.blocksForSplit('s').single;
        Future<void> choose(String action) async {
          await tester.tap(find.text('Block 1'));
          await tester.pumpAndSettle();
          await tapVisible(tester, find.text(action));
          await tester.pumpAndSettle();
        }

        await choose('Program weeks');
        await tapVisible(
          tester,
          find.byKey(const ValueKey('program-week-1-focus')),
        );
        await tester.pumpAndSettle();
        await tapVisible(tester, find.widgetWithText(TextButton, 'Deload'));
        await tester.pumpAndSettle();
        await tapVisible(tester, find.byTooltip('Done'));
        await tester.pumpAndSettle();
        await tapVisible(tester, find.text('Save'));
        await pumpUntil(
          tester,
          () => HiveService.getPlanById('p')!.blockPrograms != null,
        );
        await pumpWithStorage(tester);
        expect(
          BlockProgram.of(
            HiveService.getPlanById('p')!,
            block.id,
          ).week(1)!.isDeload,
          isTrue,
        );
        expect(find.byKey(const ValueKey('week-program')), findsOneWidget);
        await choose('Review block');
        expect(find.byKey(const ValueKey('review-week-1')), findsOneWidget);
        expect(find.textContaining('Deload'), findsWidgets);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await choose('Repeat block');
        await tester.tap(find.widgetWithText(ElevatedButton, 'Repeat'));
        await pumpUntil(
          tester,
          () => (HiveService.getPlanById('p')!.blockPrograms?.length ?? 0) == 2,
        );
        await pumpWithStorage(tester);
        final copy = HiveService.blocksForSplit('s').last;
        expect(
          BlockProgram.of(HiveService.getPlanById('p')!, copy.id).repeatOf,
          block.id,
        );
        expect(
          HiveService.progressForPlan('s', 'p')!.activeWeekId,
          initial.activeWeekId,
        );
        expect(HiveService.getAllSessionsRaw(), isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    locationTest(
      'repeat week creates a separate pending workout and preserves progress',
      (tester) async {
        await tester.runAsync(() async {
          await TrainingBlockMigration().normalize(ownerId: null);
          final slot = HiveService.progressForPlan('s', 'p')!.activeWeekId;
          await HiveService.putSessionRaw(draft('original', slot));
        });
        await open(tester);
        await finishWorkout(tester);
        final original = HiveService.getSessionById('original')!;
        final revision = HiveService.progressForPlan('s', 'p')!.revision;
        await tester.longPress(
          find.byKey(ValueKey('training-week-${original.trainingWeekId}')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Repeat week'));
        await pumpUntil(
          tester,
          () => HiveService.getAllSessionsRaw().length == 2,
        );
        await pumpWithStorage(tester);
        final repeat = HiveService.getAllSessionsRaw().singleWhere(
          (s) => !s.isCompleted,
        );
        expect(repeat.id, isNot(original.id));
        expect(repeat.exercises.single.sets.single.done, isFalse);
        expect(repeat.exercises.single.sets.single.weight, 60);
        await tester.tap(find.bySemanticsLabel('Start workout'));
        await pumpUntil(
          tester,
          () => find.byTooltip('Finish workout').evaluate().isNotEmpty,
        );
        await pumpWithStorage(tester);
        await finishWorkout(tester);
        expect(
          HiveService.getAllSessionsRaw().where((s) => s.isCompleted),
          hasLength(2),
        );
        expect(
          HiveService.getSessionById('original')!.toJson(),
          original.toJson(),
        );
        expect(HiveService.progressForPlan('s', 'p')!.revision, revision);
        expect(tester.takeException(), isNull);
      },
    );

    locationTest(
      'deleting the block being viewed falls back to the active week',
      (tester) async {
        await tester.runAsync(() async {
          await TrainingBlockMigration().normalize(ownerId: null);
          await TrainingBlockRepository(
            ownerId: () => null,
          ).createBlock(splitId: 's', name: 'Strength', weekCount: 3);
        });
        await open(tester);
        await tester.tap(find.text('Block 1'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Strength'));
        await pumpWithStorage(tester);
        expect(find.text('Strength · Week 1'), findsOneWidget);

        await openBlockMenuAction(tester, 'Strength', 'Edit block');
        expect(find.text('Delete block'), findsOneWidget);
        await tapVisible(tester, find.text('Delete block'));
        await tester.pumpAndSettle();
        expect(find.text('Delete Strength?'), findsOneWidget);
        await tester.runAsync(
          () => tester.tap(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.text('Delete'),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.text('Strength deleted').evaluate().isNotEmpty,
        );
        await pumpWithStorage(tester);
        await tester.pumpAndSettle();

        expect(find.text('Strength deleted'), findsOneWidget);
        expect(find.text('Block 1 · Week 1'), findsOneWidget);
        expect(find.text('Strength · Week 1'), findsNothing);
        expect(HiveService.blocksForSplit('s').map((b) => b.name), ['Block 1']);
        expect(
          HiveService.readTrainingGraph(ownerId: null).validate,
          returnsNormally,
        );
      },
    );

    locationTest(
      'the block the workout is in cannot be deleted and can be shortened '
      'only to its reached week',
      (tester) async {
        await tester.runAsync(() async {
          await TrainingBlockMigration().normalize(ownerId: null);
          final repo = TrainingBlockRepository(ownerId: () => null);
          final first = repo.blocksForSplit('s').single;
          await repo.updateBlock(
            splitId: 's',
            blockId: first.id,
            name: first.name,
            weekCount: 4,
          );
          await repo.createBlock(splitId: 's', name: 'Strength', weekCount: 3);
        });
        await open(tester);
        await openBlockMenuAction(tester, 'Block 1', 'Edit block');
        expect(
          find.text(
            'A workout is in this block right now. Move it to another block '
            'first.',
          ),
          findsOneWidget,
        );
        expect(
          tester
              .widget<ButtonStyleButton>(
                find.ancestor(
                  of: find.text('Delete block'),
                  matching: find.bySubtype<ButtonStyleButton>(),
                ),
              )
              .onPressed,
          isNull,
        );
        await tester.enterText(find.bySemanticsLabel('Weeks'), '1');
        await tester.runAsync(() => tester.tap(find.text('Save')));
        await pumpUntil(
          tester,
          () => HiveService.blocksForSplit('s').first.plannedWeekCount == 1,
        );
        await pumpWithStorage(tester);
        await tester.pumpAndSettle();
        expect(HiveService.blocksForSplit('s').first.plannedWeekCount, 1);
        expect(find.text('Block 1 · Week 1'), findsOneWidget);
      },
    );

    locationTest('failed save prevents changing the selected week ID', (
      tester,
    ) async {
      final second = await tester.runAsync(() async {
        await TrainingBlockMigration().normalize(ownerId: null);
        final repo = TrainingBlockRepository(ownerId: () => null);
        final week = await repo.appendWeek(
          's',
          repo.blocksForSplit('s').single.id,
        );
        final p = HiveService.progressForPlan('s', 'p')!;
        await HiveService.putWorkoutProgressRaw(
          p.copyWith(availableWeekIds: [p.activeWeekId, week.id]),
        );
        return week;
      });
      final failing = _FailingSessions();
      await open(tester, sessionProvider: failing);
      await tester.tap(find.text('Add set'));
      await pumpWithStorage(tester);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('training-week-${second!.id}')));
      await pumpWithStorage(tester);
      expect(find.text('Block 1 · Week 1'), findsOneWidget);
      expect(failing.attempts, greaterThanOrEqualTo(2));
    });
    locationTest(
      'four-week block prompts only after Week 4; dismissal retains saved result',
      (tester) async {
        final service = WorkoutProgressionService(ownerId: () => null);
        Future<void> logWeek(int number) async {
          final progress = HiveService.progressForPlan('s', 'p')!;
          await HiveService.putSessionRaw(
            draft(
              'done-$number',
              progress.activeWeekId,
            ).copyWith(weekNumber: number),
          );
          await service.complete('done-$number');
        }

        await tester.runAsync(() async {
          await TrainingBlockRepository(
            ownerId: () => null,
          ).createBlock(splitId: 's', name: 'Block 1', weekCount: 4);
          await TrainingBlockMigration().normalize(ownerId: null);
          for (var number = 1; number <= 3; number++) {
            await logWeek(number);
          }
        });
        await open(tester);
        expect(find.text('Block 1 · Week 4'), findsOneWidget);
        expect(find.byType(BottomSheet), findsNothing);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() => logWeek(4));
        await open(tester);
        expect(find.text('Choose next week'), findsWidgets);
        expect(find.text('Add week'), findsOneWidget);
        expect(find.text('Create block'), findsOneWidget);
        expect(
          find.text(
            'You finished Week 4 of Block 1. Choose where Push goes next.',
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Not now'));
        await tester.pumpAndSettle();
        expect(find.text('Choose next week'), findsOneWidget);
        expect(HiveService.getAllTrainingWeeksRaw(), hasLength(4));
        expect(HiveService.getAllSessionsRaw(), hasLength(4));
      },
    );
    locationTest(
      'exact timer permission does not follow browsing to another started draft',
      (tester) async {
        final rows = await tester.runAsync(() async {
          await TrainingBlockMigration().normalize(ownerId: null);
          final repo = TrainingBlockRepository(ownerId: () => null);
          final first =
              repo
                  .weeksForBlock('s', repo.blocksForSplit('s').single.id)
                  .single;
          final second = await repo.appendWeek('s', first.blockId);
          final exact = WorkoutSession(
            id: 'exact',
            splitId: 's',
            planId: 'p',
            planName: 'Push',
            date: now,
            trainingWeekId: first.id,
            exercises: [],
            isCompleted: false,
            startedAt: now,
          );
          await HiveService.putSessionRaw(exact);
          await HiveService.putSessionRaw(
            exact.copyWith(
              id: 'other-started',
              trainingWeekId: second.id,
              weekNumber: 2,
            ),
          );
          return (exact, second.id);
        });
        await open(tester, exact: rows!.$1);
        await tester.tap(find.byKey(ValueKey('training-week-${rows.$2}')));
        await pumpWithStorage(tester);
        // Neither the clock nor Finish may act for the browsed draft.
        final buttons = tester.widgetList<TextButton>(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byType(TextButton),
          ),
        );
        expect(buttons, isNotEmpty);
        for (final button in buttons) {
          expect(button.onPressed, isNull);
        }
      },
    );

    locationTest('exact duplicate remains selected after provider reload', (
      tester,
    ) async {
      final exact = WorkoutSession(
        id: 'older',
        splitId: 's',
        planId: 'p',
        planName: 'Push',
        date: now,
        exercises: [
          Exercise(name: 'Squat', sets: [gym_set.Set(reps: 7, weight: 40)]),
        ],
      );
      await tester.runAsync(() async {
        await HiveService.putSessionRaw(exact);
        await HiveService.putSessionRaw(
          exact.copyWith(
            id: 'newer',
            date: now.add(const Duration(days: 1)),
            exercises: [
              Exercise(
                name: 'Squat',
                sets: [gym_set.Set(reps: 12, weight: 60)],
              ),
            ],
          ),
        );
      });
      final sessions = WorkoutSessionProvider();
      await open(tester, exact: exact, sessionProvider: sessions);
      expect(
        tester
            .widget<ExerciseCard>(find.byType(ExerciseCard).first)
            .exercise
            .sets
            .single
            .reps,
        7,
      );
      sessions.loadSessions();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ExerciseCard>(find.byType(ExerciseCard).first)
            .exercise
            .sets
            .single
            .reps,
        7,
      );
    });
  });
}

class _FailingSessions extends WorkoutSessionProvider {
  int attempts = 0;
  @override
  Future<void> upsertSession(WorkoutSession session) async {
    attempts++;
    throw StateError('disk');
  }
}
