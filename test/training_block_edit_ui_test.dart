import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/split.dart' as gym;
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_progress.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/providers/training_block_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/screens/home_screen.dart';
import 'package:gymapp/screens/plan_editor_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/workout/training_block_dialogs.dart';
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
  TrainingBlock block({int? planned = 3}) => TrainingBlock(
    id: 'b',
    splitId: 's',
    name: 'Strength',
    position: 0,
    createdAt: now,
    plannedWeekCount: planned,
  );

  String weeksText(WidgetTester tester) =>
      tester
          .widget<TextField>(
            find.descendant(
              of: find.byType(TextFormField).last,
              matching: find.byType(TextField),
            ),
          )
          .controller!
          .text;

  group('block dialogs', () {
    Future<void> open(
      WidgetTester tester,
      Future<void> Function(BuildContext) show,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(const Color(0xFF008D8D), Brightness.light),
          home: Builder(
            builder:
                (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => show(context),
                    child: const Text('Open'),
                  ),
                ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'editing a block refuses fewer weeks than it has and saves the rest',
      (tester) async {
        (String, int?)? saved;
        await open(
          tester,
          (c) => TrainingBlockDialogs.edit(
            c,
            block(),
            currentWeekCount: 3,
            onSave: (name, count) async {
              saved = (name, count);
              return block();
            },
          ),
        );
        expect(find.text('Edit block'), findsOneWidget);
        expect(weeksText(tester), '3');
        await tester.enterText(find.bySemanticsLabel('Weeks'), '2');
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(saved, isNull);
        expect(find.textContaining('Weeks can only be added'), findsOneWidget);

        await tester.tap(find.byTooltip('More weeks'));
        await tester.pumpAndSettle();
        expect(weeksText(tester), '3');
        await tester.tap(find.byTooltip('More weeks'));
        await tester.pumpAndSettle();
        expect(weeksText(tester), '4');
        await tester.enterText(find.bySemanticsLabel('Block name'), 'Power');
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(saved, ('Power', 4));
      },
    );

    group('shorten and delete', () {
      IconButton stepper(WidgetTester tester, String tip) =>
          tester.widget<IconButton>(
            find.ancestor(
              of: find.byTooltip(tip),
              matching: find.byType(IconButton),
            ),
          );
      Future<void> confirmDelete(WidgetTester tester) async {
        await tapVisible(tester, find.text('Delete block'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Delete'),
          ),
        );
      }

      Future<TrainingBlockEditResult? Function()> openEdit(
        WidgetTester tester, {
        int? minimum,
        Future<void> Function()? onDelete,
        List<(String, int?)>? saved,
      }) async {
        TrainingBlockEditResult? result;
        var finished = false;
        await open(tester, (c) async {
          result = await TrainingBlockDialogs.edit(
            c,
            block(planned: 4),
            currentWeekCount: 4,
            minimumWeekCount: minimum,
            onDelete: onDelete,
            onSave: (name, count) async {
              saved?.add((name, count));
              return block(planned: count);
            },
          );
          finished = true;
        });
        return () {
          expect(finished, isTrue);
          return result;
        };
      }

      testWidgets('a block can be shortened to the weeks already reached', (
        tester,
      ) async {
        final saved = <(String, int?)>[];
        final result = await openEdit(
          tester,
          minimum: 2,
          onDelete: () async {},
          saved: saved,
        );
        await tester.enterText(find.bySemanticsLabel('Weeks'), '1');
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(saved, isEmpty);
        expect(find.text('Choose 2–52 weeks.'), findsOneWidget);

        // Stepping from the invalid 1 lands on the floor.
        await tester.tap(find.byTooltip('More weeks'));
        await tester.pumpAndSettle();
        expect(weeksText(tester), '2');
        expect(stepper(tester, 'Fewer weeks').onPressed, isNull);
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(saved, [('Strength', 2)]);
        final r = result();
        expect(r, isA<TrainingBlockSaved>());
        expect((r! as TrainingBlockSaved).block.plannedWeekCount, 2);
      });

      testWidgets('confirming deletes and reports it; cancelling does not', (
        tester,
      ) async {
        var deletes = 0;
        final result = await openEdit(
          tester,
          minimum: 4,
          onDelete: () async => deletes++,
        );
        await tapVisible(tester, find.text('Delete block'));
        await tester.pumpAndSettle();
        expect(find.text('Delete Strength?'), findsOneWidget);
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Cancel'),
          ),
        );
        await tester.pumpAndSettle();
        expect(deletes, 0);
        expect(find.text('Edit block'), findsOneWidget);

        await confirmDelete(tester);
        await tester.pumpAndSettle();
        expect(deletes, 1);
        expect(find.text('Edit block'), findsNothing);
        final r = result();
        expect(r, isA<TrainingBlockDeleted>());
        expect((r! as TrainingBlockDeleted).name, 'Strength');
      });

      for (final (error, message) in <(Object, String)>[
        (
          const TrainingBlockDeletionException(
            TrainingBlockDeletionReason.inUse,
          ),
          'This block is in use on another device.',
        ),
        (
          StateError('socket'),
          'Could not delete. Check your connection and try again.',
        ),
      ]) {
        testWidgets('a failed delete says "$message" and can be retried', (
          tester,
        ) async {
          var attempts = 0;
          await openEdit(
            tester,
            minimum: 4,
            onDelete: () async {
              attempts++;
              throw error;
            },
          );
          for (var i = 1; i <= 2; i++) {
            await confirmDelete(tester);
            await tester.pumpAndSettle();
            expect(attempts, i);
            expect(find.text(message), findsOneWidget);
            expect(find.text('Edit block'), findsOneWidget);
          }
        });
      }
    });
  });

  group('plan editor', () {
    final storage = HiveTestHarness();

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await storage.open(includeSplits: true);
      await HiveService.putSplitRaw(
        gym.Split(id: 's', name: 'Training', createdAt: now),
      );
      await TrainingBlockMigration().normalize(ownerId: null);
    });

    void editorTest(String name, Future<void> Function(WidgetTester) body) =>
        testWidgets(name, (tester) async {
          try {
            await body(tester);
          } finally {
            await closeStorageWithFrames(tester, storage.close);
          }
        });

    Future<void> pumpEditor(WidgetTester tester, {WorkoutPlan? plan}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 880);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(
              create: (_) => SplitProvider(userIdProvider: () => null),
            ),
            ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
            ChangeNotifierProvider(
              create:
                  (c) => TrainingBlockProvider(
                    splitProvider: c.read<SplitProvider>(),
                    ownerId: () => null,
                  ),
            ),
          ],
          child: MaterialApp(
            theme: buildTheme(const Color(0xFF008D8D), Brightness.light),
            home:
                plan == null
                    ? const PlanEditorScreen.create()
                    : PlanEditorScreen.edit(plan),
          ),
        ),
      );
      await pumpWithStorage(tester);
    }

    Future<TrainingBlock> seed(
      WidgetTester tester,
      String name,
      int weeks,
    ) async {
      final created = await tester.runAsync(
        () => TrainingBlockRepository(
          ownerId: () => null,
        ).createBlock(splitId: 's', name: name, weekCount: weeks),
      );
      return created!;
    }

    WorkoutPlan existingPlan() => WorkoutPlan(
      id: 'existing',
      splitId: 's',
      name: 'Push',
      exercises: [ExerciseTemplate(name: 'Squat', sets: 1)],
    );

    /// Taps something that writes to storage, and waits for [done].
    Future<void> tapAndWait(
      WidgetTester tester,
      Finder finder,
      bool Function() done,
    ) async {
      await tester.runAsync(() => tester.tap(finder));
      await pumpUntil(tester, done);
      await pumpWithStorage(tester);
    }

    /// Whether the plan called [name] is stored with its place in the block.
    bool planStored(String name) => HiveService.getPlans().any(
      (plan) =>
          plan.name == name &&
          HiveService.progressForPlan('s', plan.id!) != null,
    );

    Future<void> fillPlan(WidgetTester tester) async {
      await tester.enterText(find.byType(TextField).first, 'Pull');
      await tester.tap(find.text('Add exercise'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chest'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bench Press'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      // From a category, Done first returns to the groups.
      if (find.text('Done').evaluate().isNotEmpty) {
        await tester.tap(find.text('Done'));
        await tester.pumpAndSettle();
      }
    }

    Future<void> confirmDeleteBlock(WidgetTester tester) async {
      await tapVisible(tester, find.text('Delete block'));
      await tester.pumpAndSettle();
      await tapAndWait(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Delete'),
        ),
        () => find.textContaining(' deleted').evaluate().isNotEmpty,
      );
    }

    editorTest('a split\'s first plan starts at Week 1 without being asked', (
      tester,
    ) async {
      await pumpEditor(tester);
      expect(find.text('Starting week'), findsNothing);
      expect(find.text('Block 1 · Week 1'), findsNothing);

      await fillPlan(tester);
      await tapAndWait(tester, find.text('Save'), () => planStored('Pull'));

      final saved = HiveService.getPlans().single;
      final progress = HiveService.progressForPlan('s', saved.id!)!;
      final week = HiveService.getTrainingWeekById(progress.activeWeekId)!;
      final block = HiveService.blocksForSplit('s').single;
      expect(week.blockId, block.id);
      expect(week.number, 1);
      expect(progress.state, WorkoutProgressState.ready);
      expect(block.plannedWeekCount, kDefaultBlockWeeks);
    });

    editorTest(
      'a new plan can start in a later week of a block made on the way',
      (tester) async {
        await tester.runAsync(() => HiveService.createPlan(existingPlan()));
        await pumpEditor(tester);
        await fillPlan(tester);
        await tester.tap(find.text('Starting week'));
        await tester.pumpAndSettle();
        expect(find.text('Training blocks'), findsNothing);
        expect(find.textContaining('shared by every workout'), findsOneWidget);

        await tester.tap(find.text('Create block'));
        await tester.pumpAndSettle();
        expect(weeksText(tester), '4');
        await tester.enterText(find.bySemanticsLabel('Block name'), 'Power');
        await tester.tap(find.text('Create'));
        await pumpWithStorage(tester);
        // The new block is selected at Week 1 and offers its planned weeks.
        expect(find.text('Week 4'), findsOneWidget);
        await tester.tap(find.text('Week 3'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Use this week'));
        await tester.pumpAndSettle();
        expect(find.text('Power · Week 3'), findsOneWidget);

        await tapAndWait(tester, find.text('Save'), () => planStored('Pull'));
        final saved = HiveService.getPlans().singleWhere(
          (p) => p.name == 'Pull',
        );
        final progress = HiveService.progressForPlan('s', saved.id!)!;
        final week = HiveService.getTrainingWeekById(progress.activeWeekId)!;
        expect(HiveService.getTrainingBlockById(week.blockId)!.name, 'Power');
        expect(week.number, 3);
        expect(progress.state, WorkoutProgressState.ready);
        expect(
          HiveService.readTrainingGraph(ownerId: null).validate,
          returnsNormally,
        );
      },
    );

    for (final other in [4, 8]) {
      editorTest(
        'a rename saved after a sync resized the block to $other keeps the '
        'length the other device set',
        (tester) async {
          final strength = await seed(tester, 'Strength', 6);
          final plan = WorkoutPlan(
            id: 'p',
            splitId: 's',
            name: 'Push',
            exercises: [ExerciseTemplate(name: 'Squat', sets: 1)],
          );
          await tester.runAsync(() async {
            await HiveService.createPlan(
              plan,
              startingWeekId:
                  HiveService.startingWeeksForBlock('s', strength.id)[1].id,
            );
          });
          await pumpEditor(tester, plan: HiveService.getPlanById('p'));
          await tester.tap(find.text('Training block'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Edit Strength'));
          await tester.pumpAndSettle();
          expect(weeksText(tester), '6');
          // A sync brings another device's length while the dialog is open.
          await tester.runAsync(
            () => TrainingBlockRepository(ownerId: () => null).updateBlock(
              splitId: 's',
              blockId: strength.id,
              name: 'Strength',
              weekCount: other,
            ),
          );
          final resized = HiveService.getTrainingBlockById(strength.id)!;
          expect(resized.plannedWeekCount, other);
          expect(resized.plannedWeekCountUpdatedAt, isNotNull);
          await tester.enterText(find.bySemanticsLabel('Block name'), 'Power');
          await tester.tap(
            find.descendant(
              of: find.byType(BottomSheet),
              matching: find.text('Save'),
            ),
          );
          await pumpWithStorage(tester);
          final saved = HiveService.getTrainingBlockById(strength.id)!;
          expect(saved.name, 'Power');
          expect(saved.plannedWeekCount, other);
          expect(
            saved.plannedWeekCountUpdatedAt,
            resized.plannedWeekCountUpdatedAt,
          );
        },
      );
    }

    editorTest(
      'duplicating a plan from Home puts the copy in the chosen week',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(400, 880);
        addTearDown(tester.view.reset);
        final original = WorkoutPlan(
          id: 'p',
          splitId: 's',
          name: 'Push',
          exercises: [ExerciseTemplate(name: 'Squat', sets: 1)],
        );
        await tester.runAsync(() => HiveService.createPlan(original));
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider(
                create: (_) => SplitProvider(userIdProvider: () => null),
              ),
              ChangeNotifierProvider(
                create: (c) => WorkoutPlanProvider(c.read<SplitProvider>()),
              ),
              ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
              ChangeNotifierProvider(
                create:
                    (c) => TrainingBlockProvider(
                      splitProvider: c.read<SplitProvider>(),
                      ownerId: () => null,
                    ),
              ),
            ],
            child: MaterialApp(
              theme: buildTheme(const Color(0xFF008D8D), Brightness.light),
              home: const HomeScreen(),
            ),
          ),
        );
        await pumpWithStorage(tester);
        await tester.tap(find.text('Manage'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Plan actions'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Duplicate plan'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Create block'));
        await tester.pumpAndSettle();
        await tester.enterText(find.bySemanticsLabel('Block name'), 'Power');
        await tester.tap(find.text('Create'));
        await pumpWithStorage(tester);
        expect(find.text('Week 4'), findsOneWidget);
        await tester.tap(find.text('Week 3'));
        await tester.pumpAndSettle();
        // Choosing the week starts the copy at once, behind a progress dialog.
        await tapAndWait(
          tester,
          find.text('Use this week'),
          () => planStored('Push (Copy)'),
        );
        final copy = HiveService.getPlans(
          splitId: 's',
        ).singleWhere((p) => p.name == 'Push (Copy)');
        final progress = HiveService.progressForPlan('s', copy.id!)!;
        final week = HiveService.getTrainingWeekById(progress.activeWeekId)!;
        expect(HiveService.getTrainingBlockById(week.blockId)!.name, 'Power');
        expect(week.number, 3);
        expect(progress.state, WorkoutProgressState.ready);
        expect(
          HiveService.readTrainingGraph(ownerId: null).validate,
          returnsNormally,
        );
      },
    );

    editorTest('deleting the block with the chosen starting week lands the '
        'plan in a live block', (tester) async {
      final power = await seed(tester, 'Power', 4);
      await pumpEditor(tester);
      await fillPlan(tester);
      await tester.tap(find.text('Starting week'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Power'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Week 3'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use this week'));
      await tester.pumpAndSettle();
      expect(find.text('Power · Week 3'), findsOneWidget);

      await tester.tap(find.text('Power · Week 3'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Edit Power'));
      await tester.pumpAndSettle();
      await confirmDeleteBlock(tester);
      expect(find.text('Power deleted'), findsOneWidget);
      expect(HiveService.getTrainingBlockById(power.id)!.deletedAt, isNotNull);
      // Dismiss without confirming: the editor must not keep the dead week.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Block 1 · Week 1'), findsOneWidget);

      await tapAndWait(tester, find.text('Save'), () => planStored('Pull'));
      final saved = HiveService.getPlans().single;
      final progress = HiveService.progressForPlan('s', saved.id!)!;
      final week = HiveService.getTrainingWeekById(progress.activeWeekId)!;
      expect(week.blockId, isNot(power.id));
      expect(HiveService.getTrainingBlockById(week.blockId)!.deletedAt, isNull);
      expect(
        HiveService.readTrainingGraph(ownerId: null).validate,
        returnsNormally,
      );
    });
  });
}
