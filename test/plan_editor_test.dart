import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/data/plan_starters.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/screens/plan_editor_screen.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';

void main() {
  final hiveHarness = HiveTestHarness();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
    );
    await hiveHarness.open();
  });

  setUp(() async {
    await ExerciseCatalog.clear();
    await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
  });

  Future<void> pumpEditor(WidgetTester tester, {WorkoutPlan? plan}) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 880);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => WorkoutPlanProvider(),
        child: MaterialApp(
          home:
              plan == null
                  ? const PlanEditorScreen.create()
                  : PlanEditorScreen.edit(plan),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Saves, and waits until storage holds what [stored] looks for.
  Future<void> save(WidgetTester tester, bool Function() stored) async {
    await tester.runAsync(() => tester.tap(find.text('Save')));
    await pumpUntil(tester, stored);
    await pumpWithStorage(tester);
  }

  Future<void> openExerciseGroup(WidgetTester tester) async {
    await tester.tap(find.text('Add exercise'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chest'));
    await tester.pumpAndSettle();
  }

  Future<void> closeExercisePicker(WidgetTester tester) async {
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    // From a category or selected review, Done first returns to the groups.
    if (find.text('Done').evaluate().isNotEmpty) {
      expect(find.byKey(const ValueKey('muscle-group-grid')), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
    }
    expect(find.text('Add exercises'), findsNothing);
    expect(find.text('Done'), findsNothing);
  }

  Future<void> press(WidgetTester tester, Finder choice) async {
    await tester.ensureVisible(choice);
    await tester.pumpAndSettle();
    await tester.tap(choice);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'exercise options persist progression, assistance and a pairing',
    (tester) async {
      await pumpEditor(
        tester,
        plan: WorkoutPlan(
          id: 'pair',
          name: 'Pull',
          exercises: [
            for (final name in ['Pull-ups', 'Bicep Curl'])
              ExerciseTemplate(
                name: name,
                sets: 1,
                setTargets: [SetTemplate(weight: 10, reps: 8)],
              ),
          ],
        ),
      );
      await press(tester, find.bySemanticsLabel('Exercise options').first);
      await press(tester, find.byKey(const ValueKey('progression-model')));
      await press(tester, find.text('Double progression').last);
      // A figure tapped docks its tuner in place of the sheet's actions.
      await press(
        tester,
        find.byKey(const ValueKey('exercise-option-repsMax')),
      );
      expect(find.text('Done'), findsNothing);
      await press(tester, find.bySemanticsLabel('More maximum reps'));
      await press(tester, find.byTooltip('Done'));
      await press(tester, find.text('Assisted'));
      await press(tester, find.text('Superset with next'));
      await press(tester, find.text('Done'));
      await save(
        tester,
        () =>
            HiveService.getPlanById('pair')?.exercises.first.loadMode ==
            'assisted',
      );
      final exercises = HiveService.getPlanById('pair')!.exercises;
      expect(exercises.first.progression?['model'], 'double');
      expect(exercises.first.progression?['repsMax'], 13);
      expect(exercises.first.setTargets!.first.weight, -10);
      expect(exercises.first.loadMode, 'assisted');
      expect(exercises.first.supersetGroup, isNotNull);
      expect(exercises.last.supersetGroup, exercises.first.supersetGroup);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('guidance follows the set count', (tester) async {
    await pumpEditor(
      tester,
      plan: WorkoutPlan(
        id: 'ranged',
        name: 'Legs',
        exercises: [
          ExerciseTemplate(
            name: 'Squat',
            sets: 3,
            prescription: '3 x 8-12',
            effort: 'RIR 2',
            progression: const {
              'model': 'total',
              'increment': 2.5,
              'targetTotal': 36,
              'backoffPercent': 10,
            },
            setTargets: [
              for (var i = 0; i < 3; i++)
                SetTemplate(weight: 60, reps: 8, repsMin: 8, repsMax: 12),
            ],
          ),
        ],
      ),
    );
    expect(find.textContaining('3 × 8–12 · RPE 8'), findsOneWidget);
    await press(tester, find.bySemanticsLabel('Add set').first);
    expect(find.textContaining('3 × 8–12'), findsNothing);
    expect(find.textContaining('4 × 8–12 · RPE 8'), findsOneWidget);
    await save(
      tester,
      () => HiveService.getPlanById('ranged')?.exercises.single.sets == 4,
    );
    final saved = HiveService.getPlanById('ranged')!.exercises.single;
    expect(saved.sets, 4);
    expect(saved.prescription, isNot('3 x 8-12'));
    expect(saved.guidanceLine, startsWith('4 × 8–12'));
    expect(saved.targetAt(3)?.repsMax, 12);
    expect(saved.progression?['targetTotal'], isNull);
  });

  testWidgets('selected review includes custom exercises and dismiss retains', (
    tester,
  ) async {
    await pumpEditor(tester);
    await tester.tap(find.text('Add exercise'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Create custom exercise'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Cable Halo');
    tester.testTextInput.hide();
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Create'));
      await SyncService.instance.runExclusiveLocalMutation(() async {});
    });
    await tester.pumpAndSettle();

    await tester.tap(find.text('Selected (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Selected exercises'), findsOneWidget);
    expect(find.text('Cable Halo'), findsWidgets);
    expect(find.text('Custom'), findsOneWidget);

    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.text('Add exercises'), findsNothing);
    expect(find.text('Cable Halo'), findsOneWidget);
    expect(HiveService.getPlans(), isEmpty);
  });

  testWidgets(
    'leaving with unsaved edits asks first, and only Discard leaves',
    (tester) async {
      await pumpEditor(tester);
      await tester.enterText(find.byType(TextField).first, 'Push Day');
      await tester.tapAt(const Offset(32, 48));
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(find.text('Push Day'), findsOneWidget);

      await tester.tapAt(const Offset(32, 48));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(find.text('New plan'), findsNothing);
    },
  );

  testWidgets('saving an incomplete plan says what is missing', (tester) async {
    await pumpEditor(tester);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Name this plan to save it'), findsOneWidget);
    expect(find.text('Add at least one exercise to save'), findsOneWidget);
    expect(HiveService.getPlans(), isEmpty);
    // Each message clears as soon as its gap is filled.
    await tester.enterText(find.byType(TextField).first, 'Push');
    await tester.pumpAndSettle();
    expect(find.text('Name this plan to save it'), findsNothing);
    expect(find.text('Add at least one exercise to save'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel(RegExp('^Start from Push day')));
    await tester.pumpAndSettle();
    expect(find.text('Add at least one exercise to save'), findsNothing);
  });

  testWidgets('a starter fills the plan, names it, and can be undone', (
    tester,
  ) async {
    await pumpEditor(tester);
    final pill = find.bySemanticsLabel(RegExp('^Start from Push day'));
    await tester.tap(pill);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).first)
          .controller
          .text,
      'Push day',
    );
    expect(find.text('Bench Press'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Bench Press'), findsNothing);
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).first)
          .controller
          .text,
      isEmpty,
    );
    expect(find.text('Leg day'), findsOneWidget);
  });

  testWidgets('a starter keeps a name the reader already typed', (
    tester,
  ) async {
    await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, 'Monday');
    await tester.tap(find.bySemanticsLabel(RegExp('^Start from Leg day')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).first)
          .controller
          .text,
      'Monday',
    );
    expect(find.text('Squat'), findsOneWidget);
  });

  testWidgets('exercises already in the plan are marked Added in the picker', (
    tester,
  ) async {
    await pumpEditor(
      tester,
      plan: WorkoutPlan(
        name: 'Push',
        exercises: [
          ExerciseTemplate(
            name: 'Bench Press',
            sets: 2,
            setTargets: [
              SetTemplate(reps: 5, weight: 80),
              SetTemplate(reps: 5, weight: 80),
            ],
          ),
        ],
      ),
    );
    await openExerciseGroup(tester);
    expect(find.text('Added'), findsOneWidget);
    expect(find.text('Selected (0)'), findsOneWidget);

    // A tap on it no longer drops the exercise and its targets.
    await tester.tap(find.text('Bench Press').last);
    await tester.pumpAndSettle();
    expect(find.text('Selected (0)'), findsOneWidget);
    await closeExercisePicker(tester);
    expect(find.text('80'), findsNWidgets(2));
  });

  testWidgets('custom exercise rejects blank and duplicate names', (
    tester,
  ) async {
    await pumpEditor(tester);
    await tester.tap(find.text('Add exercise'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Create custom exercise'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '   ');
    await tester.pump();
    expect(find.text('Name cannot be empty'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'Bench Press');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chest'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bench Press'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Create custom exercise'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Bench Press');
    await tester.pump();
    expect(find.text('Exercise with this name already exists'), findsOneWidget);
  });

  testWidgets('last set deletion preserves the set and shows protection', (
    tester,
  ) async {
    final plan = WorkoutPlan(
      name: 'Push',
      exercises: [
        ExerciseTemplate(
          name: 'Bench Press',
          sets: 1,
          setTargets: [SetTemplate(reps: 5, weight: 80)],
        ),
      ],
    );
    await pumpEditor(tester, plan: plan);
    await tester.longPress(find.byKey(const ValueKey('set_entry_row_0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete set'));
    await tester.pumpAndSettle();
    expect(find.text('Each exercise needs at least one set'), findsOneWidget);
    expect(find.bySemanticsLabel('Set 1 Kg'), findsOneWidget);
    expect(find.text('80'), findsOneWidget);
  });

  testWidgets('edit loads persisted set targets and reorder changes order', (
    tester,
  ) async {
    final plan = WorkoutPlan(
      name: 'Pull',
      exercises: [
        ExerciseTemplate(
          name: 'Bench Press',
          sets: 1,
          setTargets: [SetTemplate(reps: 5, weight: 80)],
        ),
        ExerciseTemplate(
          name: 'Barbell Row',
          sets: 1,
          setTargets: [SetTemplate(reps: 8, weight: 60)],
        ),
      ],
    );
    await pumpEditor(tester, plan: plan);
    expect(find.text('80'), findsOneWidget);
    await tester.ensureVisible(find.byType(ReorderableDragStartListener).last);
    await tester.timedDrag(
      find.byType(ReorderableDragStartListener).last,
      const Offset(0, -300),
      const Duration(seconds: 1),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('Barbell Row')).dy,
      lessThan(tester.getTopLeft(find.text('Bench Press')).dy),
    );
  });

  test('every starter uses exercises from the catalog, with rep targets', () {
    for (final starter in planStarters) {
      expect(starter.exercises, isNotEmpty, reason: starter.name);
      for (final exercise in starter.exercises) {
        expect(
          ExerciseCatalog.findByName(exercise.name),
          isNotNull,
          reason: '${starter.name}: ${exercise.name}',
        );
        expect(exercise.seedReps, isNotEmpty);
      }
    }
  });

  testWidgets('save persists the plan through the provider and Hive storage', (
    tester,
  ) async {
    await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, 'Persisted Push');
    await openExerciseGroup(tester);
    await tester.tap(find.text('Bench Press'));
    await tester.pumpAndSettle();
    await closeExercisePicker(tester);
    await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
    await tester.pumpAndSettle();
    for (final key in ['5', '0', '.', '2', '5', 'Next', '1', '2', 'RPE', '8']) {
      await tester.tap(find.text(key).last);
      await tester.pumpAndSettle();
    }
    // More sets follow, so the keypad's action is Next rather than Done.
    await tester.tap(find.bySemanticsLabel('Hide keypad'));
    await tester.pumpAndSettle();
    await save(tester, () => HiveService.getPlans().isNotEmpty);
    final saved = HiveService.getPlans();
    expect(saved, hasLength(1));
    expect(saved.single.name, 'Persisted Push');
    expect(saved.single.exercises.single.name, 'Bench Press');
    expect(saved.single.exercises.single.targetAt(0)!.weight, 50.25);
    expect(saved.single.exercises.single.targetAt(0)!.reps, 12);
    expect(saved.single.exercises.single.targetAt(0)!.rpe, 8);
    expect(HiveService.getSessions(), isEmpty);
  });

  testWidgets(
    'edit retains RPE when weight changes and copies it to new sets',
    (tester) async {
      final plan = WorkoutPlan(
        name: 'Effort',
        exercises: [
          ExerciseTemplate(
            name: 'Squat',
            sets: 1,
            setTargets: [SetTemplate(reps: 5, weight: 80, rpe: 8)],
          ),
        ],
      );
      await pumpEditor(tester, plan: plan);
      expect(find.bySemanticsLabel('Set 1 RPE'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
      await tester.pumpAndSettle();
      for (final key in ['9', '0']) {
        await tester.tap(find.text(key).last);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.bySemanticsLabel('Hide keypad'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add set'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Set 2 RPE'), findsOneWidget);
      await save(
        tester,
        () => HiveService.getPlans().firstOrNull?.exercises.single.sets == 2,
      );
      final targets =
          HiveService.getPlans().single.exercises.single.setTargets!;
      expect(targets.map((set) => (set.weight, set.reps, set.rpe)), [
        (90.0, 5, 8),
        (90.0, 5, 8),
      ]);
    },
  );

  testWidgets('header Back closes a dirty keypad before asking to discard', (
    tester,
  ) async {
    final plan = WorkoutPlan(
      name: 'Effort',
      exercises: [
        ExerciseTemplate(
          name: 'Squat',
          sets: 1,
          setTargets: [SetTemplate(reps: 5, weight: 80, rpe: 8)],
        ),
      ],
    );
    await pumpEditor(tester, plan: plan);
    await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('9').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Hide keypad'), findsNothing);
    expect(find.text('Discard changes?'), findsNothing);
    expect(find.byType(PlanEditorScreen), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Discard changes?'), findsOneWidget);
  });
}
