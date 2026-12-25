import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/block_program.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/load_progression.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/theme/spacing.dart';
import 'package:gymapp/utils/weight_units.dart';
import 'package:gymapp/widgets/sheet_kit.dart';
import 'package:gymapp/widgets/workout/block_program_sheets.dart';
import 'package:gymapp/widgets/workout/block_review_sheet.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'support/test_fonts.dart';

TrainingWeek week(String block, int n) => TrainingWeek(
  id: '$block-w$n',
  splitId: 's',
  blockId: block,
  number: n,
  createdAt: DateTime(2026),
);

TrainingBlock block(String id, int position) => TrainingBlock(
  id: id,
  splitId: 's',
  name: 'Block $id',
  position: position,
  createdAt: DateTime(2026),
);

WorkoutSession session(
  List<gym.Set> bench, {
  String? weekId,
  bool completed = false,
  DateTime? date,
}) => WorkoutSession(
  id: weekId ?? 'draft',
  date: date ?? DateTime(2026, 12, 1),
  planName: 'Push',
  planId: 'plan',
  splitId: 's',
  trainingWeekId: weekId,
  isCompleted: completed,
  exercises: [
    Exercise(
      name: 'Bench Press',
      exerciseId: 'builtin:bench-press',
      sets: bench,
    ),
  ],
);

/// Opens [show] from a button and settles on the sheet.
Future<void> openSheet(
  WidgetTester tester,
  void Function(BuildContext context) show,
) async {
  // A phone, 360 × 800.
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(const Color(0xFF14B8A6), Brightness.light),
      home: Builder(
        builder:
            (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => show(context),
                  child: const Text('Open'),
                ),
              ),
            ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

/// Scrolls [finder] into view, then taps it.
Future<void> tapShown(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
}

void main() {
  setUpAll(loadTestFonts);

  final base = WorkoutPlan(
    id: 'plan',
    name: 'Push',
    splitId: 's',
    exercises: [
      ExerciseTemplate(
        name: 'Bench Press',
        exerciseId: 'builtin:bench-press',
        sets: 3,
      ),
    ],
  );
  final program = BlockProgram(
    weeks: const [
      WeekProgram(focus: 'Build'),
      WeekProgram(loadPercent: 5, rpe: 8),
      WeekProgram(focus: 'Deload', sets: 2, loadPercent: -10, rpe: 6),
    ],
  );
  final plan = BlockProgram.store(base, 'a', program);

  test('a program round-trips through the plan JSON', () {
    final restored = WorkoutPlan.fromJson(plan.toJson());
    final read = BlockProgram.of(restored, 'a');
    expect(read.weeks, hasLength(3));
    expect(read.week(3)!.isDeload, isTrue);
    expect(read.week(2)!.describe(), '+5% load · Target RPE 8');
    expect(BlockProgram.of(restored, 'other').isEmpty, isTrue);
    expect(
      BlockProgram.store(plan, 'a', BlockProgram.empty).blockPrograms,
      isNull,
    );
  });

  test('build and deload ends on a lighter week', () {
    final made = BlockProgram.buildAndDeload(4);
    expect(made.weeks.map((w) => w.loadPercent), [0, 2.5, 5, -10]);
    expect(made.week(4)!.sets, 2);
    expect(made.week(4)!.isDeload, isTrue);
  });

  test('a new week scales only pending loads, from its source week', () {
    final built = session([
      gym.Set(weight: 100, reps: 5, done: true),
      gym.Set(weight: 100, reps: 5, done: false),
      gym.Set(weight: 100, reps: 5, done: false),
    ]);
    final applied = BlockProgramApplier.apply(
      built,
      plan: plan,
      week: week('a', 2),
      source: week('a', 1),
    );
    final rows = applied.exercises.single.sets;
    expect(rows[0].weight, 100, reason: 'performed rows are never changed');
    expect(rows[1].weight, 105);
    expect(rows[2].weight, 105);
  });

  test('a deload sets the working sets and the week after restores them', () {
    final week2 = session([
      for (var i = 0; i < 3; i++) gym.Set(weight: 105, reps: 5, done: false),
    ]);
    final deload = BlockProgramApplier.apply(
      week2,
      plan: plan,
      week: week('a', 3),
      source: week('a', 2),
    );
    final rows = deload.exercises.single.sets;
    expect(rows, hasLength(2));
    // 105 / 1.05 * 0.9
    expect(rows.first.weight, 90);

    final after = BlockProgramApplier.apply(
      deload,
      plan: plan,
      week: week('a', 4),
      source: week('a', 3),
    );
    expect(after.exercises.single.sets, hasLength(3));
    expect(after.exercises.single.sets.first.weight, 100);
  });

  test('a repeated block starts heavier than the one it repeats', () {
    final repeated = BlockProgram.store(
      plan,
      'b',
      BlockProgram(weeks: program.weeks, startLoadPercent: 2.5, repeatOf: 'a'),
    );
    final fromDeload = BlockProgramApplier.apply(
      session([gym.Set(weight: 90, reps: 5, done: false)]),
      plan: repeated,
      week: week('b', 1),
      source: week('a', 3),
    );
    // 90 / 0.9 * 1.025, and the deload's two sets go back to the plan's three.
    final rows = fromDeload.exercises.single.sets;
    expect(rows, hasLength(3));
    expect(rows.map((s) => s.weight), everyElement(102.5));
  });

  test('bodyweight and assisted rows keep their values', () {
    final applied = BlockProgramApplier.apply(
      session([
        gym.Set(weight: 0, reps: 10, done: false),
        gym.Set(weight: -20, reps: 8, done: false),
      ]),
      plan: plan,
      week: week('a', 2),
      source: week('a', 1),
    );
    expect(applied.exercises.single.sets.map((s) => s.weight), [0, -20]);
  });

  test('the review compares each week with the block it repeats', () {
    final repeated = BlockProgram.store(
      plan,
      'b',
      BlockProgram(weeks: program.weeks, repeatOf: 'a'),
    );
    final blocks = [block('a', 0), block('x', 1), block('b', 2)];
    final weeksByBlock = {
      'a': [week('a', 1), week('a', 2)],
      'x': [week('x', 1)],
      'b': [week('b', 1)],
    };
    final logs = [
      session(
        [gym.Set(weight: 100, reps: 5), gym.Set(weight: 100, reps: 5)],
        weekId: 'a-w1',
        completed: true,
      ),
      session(
        [gym.Set(weight: 110, reps: 5), gym.Set(weight: 100, reps: 5)],
        weekId: 'b-w1',
        completed: true,
        date: DateTime(2026, 12, 20),
      ),
    ];
    final review = BlockReview.build(
      plan: repeated,
      block: blocks[2],
      blocks: blocks,
      weeksByBlock: weeksByBlock,
      sessions: logs,
      weekCount: 3,
    );
    expect(BlockReview.comparedWith(repeated, blocks[2], blocks)!.id, 'a');
    expect(review, hasLength(3));
    final first = review.first;
    expect(first.logged, isTrue);
    expect(first.volume, 1050);
    expect(first.equivalent!.volume, 1000);
    expect(first.volumeChange, closeTo(5, 0.001));
    expect(first.liftsBetter, (better: 1, compared: 1));
    expect(review[1].logged, isFalse);
    expect(review[2].program!.isDeload, isTrue);
  });

  group('scaled loads', () {
    final climb = BlockProgram(
      weeks: const [
        WeekProgram(),
        WeekProgram(loadPercent: 2.5),
        WeekProgram(loadPercent: 5),
      ],
    );
    WorkoutPlan planOf(ExerciseTemplate template, [BlockProgram? p]) =>
        BlockProgram.store(
          WorkoutPlan(
            id: 'plan',
            name: 'Push',
            splitId: 's',
            exercises: [template],
          ),
          'a',
          p ?? climb,
        );
    final bench = ExerciseTemplate(
      name: 'Bench Press',
      exerciseId: 'builtin:bench-press',
      sets: 1,
    );
    double scaled(
      double kg, {
      String unit = 'kg',
      ExerciseTemplate? template,
    }) =>
        BlockProgramApplier.apply(
          session([gym.Set(weight: kg, reps: 5, done: false)]),
          plan: planOf(template ?? bench),
          week: week('a', 2),
          source: week('a', 1),
          unit: unit,
        ).exercises.single.sets.single.weight;

    test('round to the load step, not to half a unit', () {
      expect(
        kilogramsToUnit(scaled(unitToKilograms(135, 'lb'), unit: 'lb'), 'lb'),
        closeTo(140, 0.001),
      );
      expect(scaled(60), 62.5);
      expect(scaled(22.5), 22.5, reason: 'no 23 kg dumbbell');
      expect(
        scaled(
          60,
          template: bench.copyWith(
            progression:
                const ProgressionRule(
                  model: ProgressionModel.linear,
                  incrementKg: 1.25,
                ).toMap(),
          ),
        ),
        61.25,
        reason: 'the exercise\'s own step',
      );
    });

    test('a step too coarse for the change leaves the load as it is', () {
      double at(double kg, double percent) =>
          BlockProgramApplier.scale(kg, 1 + percent / 100, 2.5);
      for (final kg in [1.0, 6.0, 8.0, 28.0]) {
        expect(scaled(kg), kg, reason: '$kg kg at +2.5%');
        for (final percent in [2.5, 5.0, 7.5, 20.0]) {
          expect(at(kg, percent), greaterThanOrEqualTo(kg));
        }
        for (final percent in [-2.5, -10.0, -20.0]) {
          expect(at(kg, percent), lessThanOrEqualTo(kg));
          expect(at(kg, percent), greaterThan(0));
        }
        expect(at(kg, 0), kg);
      }
      expect(at(28, 10), 30);
      expect(at(28, -10), 25);
    });

    test('a load that could not move yet still grows from the start', () {
      final start = session(
        [gym.Set(weight: 28, reps: 5, done: true)],
        weekId: 'a-w1',
        completed: true,
      );
      double week3(double fromWeek2) =>
          BlockProgramApplier.apply(
            session([gym.Set(weight: fromWeek2, reps: 5, done: false)]),
            plan: planOf(bench),
            week: week('a', 3),
            source: week('a', 2),
            baseline: start,
            baselineWeek: week('a', 1),
          ).exercises.single.sets.single.weight;
      // 28 × 1.05 is 29.4.
      expect(week3(28), 30);
      expect(week3(27.5), 30, reason: 'week 2 as an older version rounded it');
    });

    test('Week 1 scales the plan\'s targets when nothing was logged', () {
      final plan = planOf(
        bench.copyWith(setTargets: [SetTemplate(reps: 5, weight: 100)]),
        BlockProgram(
          weeks: const [WeekProgram(loadPercent: -10), WeekProgram(sets: 1)],
        ),
      );
      WorkoutSession built(double kg) =>
          session([gym.Set(weight: kg, reps: 5, done: false)]);
      double first(double kg) =>
          BlockProgramApplier.apply(
            built(kg),
            plan: plan,
            week: week('a', 1),
          ).exercises.single.sets.single.weight;
      expect(first(100), 90);
      // Rows that did not come from the targets have no known start.
      expect(first(60), 60);
      expect(
        BlockProgramApplier.apply(
          built(90),
          plan: plan,
          week: week('a', 2),
          source: week('a', 1),
        ).exercises.single.sets.single.weight,
        100,
      );
    });

    test('a later week scales from the block\'s start, not last week', () {
      final plan = planOf(bench);
      final start = session(
        [gym.Set(weight: unitToKilograms(135, 'lb'), reps: 5, done: true)],
        weekId: 'a-w1',
        completed: true,
      );
      WorkoutSession built(double lb) => session([
        gym.Set(weight: unitToKilograms(lb, 'lb'), reps: 5, done: false),
      ]);
      double week3(double fromWeek2) => kilogramsToUnit(
        BlockProgramApplier.apply(
          built(fromWeek2),
          plan: plan,
          week: week('a', 3),
          source: week('a', 2),
          baseline: start,
          baselineWeek: week('a', 1),
          unit: 'lb',
        ).exercises.single.sets.single.weight,
        'lb',
      );
      // Week 2 was 135 × 1.025, rounded to 140. Week 3 is 135 × 1.05 =
      // 141.75, so 140, where scaling 140 again would give 145.
      expect(week3(140), closeTo(140, 0.001));
      // A load the lifter changed is scaled from what they lifted.
      expect(week3(145), closeTo(150, 0.001));
    });

    test('bodyweight lifts with added load keep their values', () {
      final pullUps = ExerciseTemplate(
        name: 'Pull-ups',
        exerciseId: 'builtin:pull-ups',
        sets: 1,
      );
      final applied = BlockProgramApplier.apply(
        WorkoutSession(
          id: 'draft',
          date: DateTime(2026, 12, 1),
          planName: 'Push',
          planId: 'plan',
          splitId: 's',
          isCompleted: false,
          exercises: [
            Exercise(
              name: 'Pull-ups',
              exerciseId: 'builtin:pull-ups',
              sets: [gym.Set(weight: 10, reps: 8, done: false)],
            ),
            Exercise(
              name: 'Bench Press',
              exerciseId: 'builtin:bench-press',
              loadMode: 'added',
              sets: [gym.Set(weight: 20, reps: 8, done: false)],
            ),
          ],
        ),
        plan: planOf(pullUps),
        week: week('a', 2),
        source: week('a', 1),
      );
      expect(applied.exercises.first.sets.single.weight, 10);
      expect(applied.exercises.last.sets.single.weight, 20);
    });

    test('sets a deload cut come back from the plan\'s own targets', () {
      final ramp = ExerciseTemplate(
        name: 'Bench Press',
        exerciseId: 'builtin:bench-press',
        sets: 3,
        setTargets: [
          SetTemplate(reps: 1, weight: 120),
          SetTemplate(reps: 3, weight: 110),
          SetTemplate(reps: 5, weight: 100),
        ],
      );
      final plan = planOf(
        ramp,
        BlockProgram(
          weeks: const [
            WeekProgram(),
            WeekProgram(focus: 'Deload', sets: 2, loadPercent: -10),
            WeekProgram(loadPercent: 2.5),
          ],
        ),
      );
      final after =
          BlockProgramApplier.apply(
            session([
              gym.Set(weight: 108, reps: 1, done: false),
              gym.Set(weight: 99, reps: 3, done: false),
            ]),
            plan: plan,
            week: week('a', 3),
            source: week('a', 2),
          ).exercises.single.sets;
      expect(after, hasLength(3));
      expect(after.last.reps, 5);
      expect(after.last.weight, 102.5, reason: '100 kg × 1.025');
    });
  });

  group('program weeks sheet', () {
    Future<void> openEditor(WidgetTester tester, {int? openWeek}) => openSheet(
      tester,
      (context) => showBlockProgramEditor(
        context,
        block: block('a', 0),
        weekCount: 4,
        initial: program,
        planName: 'Push',
        openWeek: openWeek,
      ),
    );

    testWidgets('each figure reads its week, its column and its value', (
      tester,
    ) async {
      await openEditor(tester);
      for (final label in [
        'Week 1 Focus, Build',
        'Week 1 Load, no change',
        'Week 2 Load, +5%',
        'Week 2 RPE, 8',
        'Week 3 Focus, Deload',
        'Week 3 Load, −10%',
        'Week 3 Sets, 2',
        'Week 4 Sets, as planned',
        'Week 4 RPE, none',
      ]) {
        expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
      }
      // Effort reads as the set table writes it.
      expect(find.text('@8'), findsOneWidget);
      expect(find.text('@6'), findsOneWidget);
    });

    testWidgets('a figure opens the dock, which tunes only its week', (
      tester,
    ) async {
      await openEditor(tester);
      expect(find.byTooltip('Done'), findsNothing);
      expect(find.text('Save'), findsOneWidget);

      await tapShown(tester, find.byKey(const ValueKey('program-week-2-load')));
      await tester.pumpAndSettle();
      // The dock takes the place of the answer while it is open.
      expect(find.byTooltip('Done'), findsOneWidget);
      expect(find.text('Save'), findsNothing);
      await tapShown(tester, find.bySemanticsLabel('More load'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Week 2 Load, +7.5%'), findsOneWidget);

      await tapShown(tester, find.byKey(const ValueKey('program-week-2-rpe')));
      await tester.pumpAndSettle();
      await tapShown(tester, find.bySemanticsLabel('Easier'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Week 2 RPE, 7'), findsOneWidget);
      expect(find.bySemanticsLabel('Week 1 Load, no change'), findsOneWidget);

      await tapShown(tester, find.byTooltip('Done'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Done'), findsNothing);
      expect(find.text('Save'), findsOneWidget);
    });

    testWidgets('a screen reader can open a figure', (tester) async {
      final handle = tester.ensureSemantics();
      await openEditor(tester);
      tester.semantics.tap(find.semantics.byLabel('Week 2 Load, +5%'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Done'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('back closes the dock before the sheet', (tester) async {
      await openEditor(tester);
      await tapShown(tester, find.byKey(const ValueKey('program-week-1-sets')));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Done'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('Done'), findsNothing);
      expect(find.text('Block a program'), findsOneWidget);
    });

    testWidgets('Deload in the focus dock sets the preset and clears it', (
      tester,
    ) async {
      await openEditor(tester);
      await tapShown(
        tester,
        find.byKey(const ValueKey('program-week-4-focus')),
      );
      await tester.pumpAndSettle();
      final deload = find.widgetWithText(TextButton, 'Deload');

      await tapShown(tester, deload);
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Week 4 Load, −10%'), findsOneWidget);
      expect(find.bySemanticsLabel('Week 4 Sets, 2'), findsOneWidget);
      expect(find.bySemanticsLabel('Week 4 RPE, 6'), findsOneWidget);
      expect(find.bySemanticsLabel('Week 4 Focus, Deload'), findsOneWidget);

      await tapShown(tester, deload);
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Week 4 Load, no change'), findsOneWidget);
      expect(find.bySemanticsLabel('Week 4 Sets, as planned'), findsOneWidget);
      expect(find.bySemanticsLabel('Week 4 RPE, none'), findsOneWidget);
    });

    testWidgets('Auto-fill builds the weeks and deloads the last', (
      tester,
    ) async {
      ProgramEdit? edit;
      await openSheet(tester, (context) async {
        edit = await showBlockProgramEditor(
          context,
          block: block('a', 0),
          weekCount: 4,
          initial: BlockProgram.empty,
          planName: 'Push',
        );
      });
      await tapShown(tester, find.text('Auto-fill'));
      await tester.pumpAndSettle();
      await tapShown(tester, find.text('Save'));
      await tester.pumpAndSettle();
      final made = BlockProgram.buildAndDeload(4);
      for (var n = 1; n <= 4; n++) {
        expect(edit!.program.week(n)!.focus, made.week(n)!.focus);
        expect(edit!.program.week(n)!.loadPercent, made.week(n)!.loadPercent);
      }
      expect(edit!.program.week(4)!.isDeload, isTrue);
    });

    testWidgets('Auto-fill can be undone until the next edit', (tester) async {
      await openEditor(tester);
      await tapShown(tester, find.text('Auto-fill'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Week 3 Focus, Deload'), findsNothing);
      await tapShown(tester, find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text('Auto-fill'), findsOneWidget);
      expect(find.bySemanticsLabel('Week 2 Load, +5%'), findsOneWidget);
      expect(find.bySemanticsLabel('Week 3 Focus, Deload'), findsOneWidget);

      await tapShown(tester, find.text('Auto-fill'));
      await tester.pumpAndSettle();
      await tapShown(tester, find.byKey(const ValueKey('program-week-1-rpe')));
      await tester.pumpAndSettle();
      await tapShown(tester, find.bySemanticsLabel('Harder'));
      await tester.pumpAndSettle();
      expect(find.text('Undo'), findsNothing);
      expect(find.text('Auto-fill'), findsOneWidget);
    });

    testWidgets('steps start from the plan count, and the chosen key is live', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await openSheet(
        tester,
        (context) => showBlockProgramEditor(
          context,
          block: block('a', 0),
          weekCount: 4,
          initial: program,
          planName: 'Push',
          plannedSets: 4,
        ),
      );
      await tapShown(tester, find.byKey(const ValueKey('program-week-4-sets')));
      await tester.pumpAndSettle();
      // The choice made reads as chosen, never as a dead key.
      expect(
        tester.getSemantics(find.bySemanticsLabel('As planned')),
        isSemantics(isSelected: true, isEnabled: true, hasTapAction: true),
      );
      await tapShown(tester, find.bySemanticsLabel('Fewer sets'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Week 4 Sets, 3'), findsOneWidget);
      await tapShown(tester, find.bySemanticsLabel('As planned'));
      await tester.pumpAndSettle();
      await tapShown(tester, find.bySemanticsLabel('More sets'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Week 4 Sets, 5'), findsOneWidget);

      await tapShown(tester, find.byKey(const ValueKey('program-week-4-rpe')));
      await tester.pumpAndSettle();
      await tapShown(tester, find.bySemanticsLabel('Easier'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Week 4 RPE, 6'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('a chosen figure stays clear of the dock rising under it', (
      tester,
    ) async {
      await openSheet(
        tester,
        (context) => showBlockProgramEditor(
          context,
          block: block('a', 0),
          weekCount: 12,
          initial: BlockProgram.empty,
          planName: 'Push',
        ),
      );
      // The lowest week whose figure shows whole above the answer.
      final viewportBottom =
          tester.getRect(find.widgetWithText(OutlinedButton, 'Cancel')).top -
          AppSpacing.lg;
      var lowest = 1;
      for (var n = 1; n <= 12; n++) {
        final cell = find.byKey(ValueKey('program-week-$n-load'));
        if (tester.getRect(cell).bottom <= viewportBottom) lowest = n;
      }
      expect(lowest, lessThan(12), reason: 'the table should scroll');
      final cell = find.byKey(ValueKey('program-week-$lowest-load'));
      await tester.tap(cell);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(cell).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(FigureDock)).top),
      );
    });

    testWidgets('the current week is marked and edits are saved', (
      tester,
    ) async {
      ProgramEdit? edit;
      await openSheet(tester, (context) async {
        edit = await showBlockProgramEditor(
          context,
          block: block('a', 0),
          weekCount: 4,
          initial: program,
          planName: 'Push',
          openWeek: 3,
        );
      });
      expect(find.bySemanticsLabel('Week 3, this week'), findsOneWidget);
      await tapShown(tester, find.byKey(const ValueKey('program-week-3-sets')));
      await tester.pumpAndSettle();
      await tapShown(tester, find.bySemanticsLabel('More sets'));
      await tapShown(tester, find.byTooltip('Done'));
      await tester.pumpAndSettle();
      await tapShown(tester, find.text('Save'));
      await tester.pumpAndSettle();
      expect(edit!.allPlans, isTrue);
      expect(edit!.program.week(3)!.sets, 3);
      expect(edit!.program.week(2)!.loadPercent, 5);
    });

    testWidgets('All plans in this split can be switched off', (tester) async {
      ProgramEdit? edit;
      await openSheet(tester, (context) async {
        edit = await showBlockProgramEditor(
          context,
          block: block('a', 0),
          weekCount: 4,
          initial: program,
          planName: 'Push',
        );
      });
      await tapShown(tester, find.text('All plans in this split'));
      await tester.pumpAndSettle();
      await tapShown(tester, find.text('Save'));
      await tester.pumpAndSettle();
      expect(edit!.allPlans, isFalse);
    });

    testWidgets('Cancel closes the editor with no answer', (tester) async {
      ProgramEdit? edit = (program: BlockProgram.empty, allPlans: true);
      await openSheet(tester, (context) async {
        edit = await showBlockProgramEditor(
          context,
          block: block('a', 0),
          weekCount: 4,
          initial: program,
          planName: 'Push',
        );
      });
      await tapShown(tester, find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(edit, isNull);
    });
  });

  group('repeat block sheet', () {
    Future<RepeatChoice?> open(
      WidgetTester tester,
      Future<void> Function() act,
    ) async {
      RepeatChoice? choice;
      await openSheet(tester, (context) async {
        choice = await showRepeatBlockDialog(
          context,
          block: block('a', 0),
          weekCount: 4,
        );
      });
      await act();
      await tester.pumpAndSettle();
      return choice;
    }

    test('a repeat counts on from the name it repeats', () {
      expect(repeatName('Strength'), 'Strength 2');
      expect(repeatName('Strength 2'), 'Strength 3');
      expect(repeatName('Block 9'), 'Block 10');
      // Digits that are part of the name are not a counter.
      expect(repeatName('5x5'), '5x5 2');
      expect(repeatName('Wendler 531'), 'Wendler 531 2');
      expect(repeatName('5/3/1'), '5/3/1 2');
      final long = repeatName('A' * 40);
      expect(long.length, 40);
      expect(long, endsWith(' 2'));
    });

    testWidgets('names the block and starts a little heavier', (tester) async {
      await open(tester, () async {
        expect(find.text('Repeat Block a'), findsOneWidget);
        expect(find.text('4 weeks, same program.'), findsOneWidget);
        expect(find.text('Block a 2'), findsOneWidget);
        expect(find.text('+2.5%'), findsOneWidget);
        await tapShown(tester, find.text('Cancel'));
      });
    });

    testWidgets('returns the trimmed name and the chosen load', (tester) async {
      final choice = await open(tester, () async {
        await tester.enterText(find.byType(TextFormField), '  Block B  ');
        await tapShown(tester, find.byTooltip('Heavier start'));
        await tapShown(tester, find.text('Repeat'));
      });
      expect(choice, (name: 'Block B', loadPercent: 5.0));
    });

    testWidgets('keeps the start within 20% either way', (tester) async {
      await open(tester, () async {
        for (var i = 0; i < 9; i++) {
          await tapShown(tester, find.byTooltip('Heavier start'));
        }
        expect(find.text('+20.0%'), findsOneWidget);
        expect(
          tester
              .widget<IconButton>(
                find.widgetWithIcon(IconButton, LucideIcons.plus),
              )
              .onPressed,
          isNull,
        );
        for (var i = 0; i < 18; i++) {
          await tapShown(tester, find.byTooltip('Lighter start'));
        }
        expect(find.text('−20.0%'), findsOneWidget);
        expect(
          tester
              .widget<IconButton>(
                find.widgetWithIcon(IconButton, LucideIcons.minus),
              )
              .onPressed,
          isNull,
        );
        await tapShown(tester, find.text('Cancel'));
      });
    });

    testWidgets('needs a name of 1 to 40 characters', (tester) async {
      await open(tester, () async {
        VoidCallback? repeat() =>
            tester
                .widget<ElevatedButton>(
                  find.widgetWithText(ElevatedButton, 'Repeat'),
                )
                .onPressed;
        await tester.enterText(find.byType(TextFormField), '   ');
        await tester.pump();
        expect(repeat(), isNull);
        await tester.enterText(find.byType(TextFormField), 'Block B');
        await tester.pump();
        expect(repeat(), isNotNull);
        await tapShown(tester, find.text('Cancel'));
      });
    });
  });

  testWidgets('the review charts each week against the compared block and '
      'lists only lifts that did not improve', (tester) async {
    WorkoutSession logged(double bench, {bool skipCurl = false}) =>
        WorkoutSession(
          id: 'log-$bench',
          date: DateTime(2026, 12, 1),
          planName: 'Push',
          planId: 'plan',
          splitId: 's',
          isCompleted: true,
          exercises: [
            Exercise(
              name: 'Bench Press',
              exerciseId: 'builtin:bench-press',
              sets: [gym.Set(weight: bench, reps: 5)],
            ),
            Exercise(
              name: 'Barbell Row',
              exerciseId: 'builtin:barbell-row',
              sets: [gym.Set(weight: 80, reps: 5)],
            ),
            Exercise(
              name: 'Dips',
              sets: [gym.Set(weight: 0, reps: skipCurl ? 0 : 8)],
            ),
          ],
        );
    final bench = ExerciseCatalog.identity(
      'Bench Press',
      'builtin:bench-press',
    );
    final row = ExerciseCatalog.identity('Barbell Row', 'builtin:barbell-row');
    final before = ReviewWeek(
      number: 1,
      session: logged(100),
      sets: 12,
      volume: 1000,
      bests: {bench: 110, row: 90},
    );
    final weeks = [
      ReviewWeek(
        number: 1,
        program: const WeekProgram(focus: 'Build', loadPercent: 5),
        session: logged(105, skipCurl: true),
        sets: 12,
        volume: 1050,
        bests: {bench: 116, row: 90},
        equivalent: before,
      ),
      ReviewWeek(number: 2, equivalent: before),
    ];
    await openSheet(
      tester,
      (context) => showBlockReview(
        context,
        block: block('b', 1),
        compared: block('a', 0),
        weeks: weeks,
        unit: 'kg',
        planName: 'Push',
      ),
    );
    expect(find.text('Push vs Block a'), findsOneWidget);
    // The chart: a round top guide, one week number per week, the legend.
    expect(
      find.bySemanticsLabel('Volume by week, Block b against Block a'),
      findsOneWidget,
    );
    expect(find.text('1.5 t'), findsOneWidget);
    // Each week number shows under its bars and again on its ledger row.
    expect(find.text('2'), findsNWidgets(2));
    // Names are said once, in the legend, not in every week.
    expect(find.text('Block b'), findsOneWidget);
    expect(find.text('Block a'), findsOneWidget);
    Finder inWeek(int n, Finder finder) => find.descendant(
      of: find.byKey(ValueKey('review-week-$n')),
      matching: finder,
    );
    // Week 1: its focus in the index column, this block's volume and the
    // change, then its sets and the volume of the compared block's week.
    expect(inWeek(1, find.text('Build')), findsOneWidget);
    expect(
      inWeek(1, find.text('1.1 t  +5%', findRichText: true)),
      findsOneWidget,
    );
    expect(inWeek(1, find.text('12 sets · was 1.0 t')), findsOneWidget);
    expect(inWeek(1, find.text('1 of 2')), findsOneWidget);
    expect(inWeek(1, find.byIcon(LucideIcons.trendingUp)), findsOneWidget);
    expect(
      inWeek(1, find.text('Barbell Row unchanged · Dips skipped')),
      findsOneWidget,
    );
    expect(find.textContaining('Improved'), findsNothing);
    // Week 2 comes after the last week logged: it is still to come, with
    // only the compared week's volume.
    expect(inWeek(2, find.text('To come')), findsOneWidget);
    expect(inWeek(2, find.text('was 1.0 t')), findsOneWidget);
    expect(inWeek(2, find.textContaining('sets')), findsNothing);
    expect(inWeek(2, find.textContaining(' of ')), findsNothing);
    expect(find.text('Not logged yet'), findsNothing);
    expect(
      find.bySemanticsLabel(
        'Week 1, Build, +5% load. Block b: 12 sets, 1.1 t, 5% more volume '
        'than Block a. Block a: 12 sets, 1.0 t. 1 of 2 lifts stronger. '
        'Barbell Row unchanged. Dips skipped.',
      ),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel('Week 2. To come. Block a: 12 sets, 1.0 t.'),
      findsOneWidget,
    );
  });

  group('review sheet', () {
    final bench = ExerciseCatalog.identity(
      'Bench Press',
      'builtin:bench-press',
    );
    WorkoutSession log(String id) => WorkoutSession(
      id: id,
      date: DateTime(2026, 12, 1),
      planName: 'Push',
      planId: 'plan',
      splitId: 's',
      isCompleted: true,
      exercises: [
        Exercise(
          name: 'Bench Press',
          exerciseId: 'builtin:bench-press',
          sets: [gym.Set(weight: 100, reps: 5)],
        ),
      ],
    );
    ReviewWeek before(int n) => ReviewWeek(
      number: n,
      session: log('before-$n'),
      sets: 10,
      volume: 1000 + n * 50,
      bests: {bench: 110},
    );
    Future<void> open(WidgetTester tester, List<ReviewWeek> weeks) => openSheet(
      tester,
      (context) => showBlockReview(
        context,
        block: block('b', 1),
        compared: block('a', 0),
        weeks: weeks,
        unit: 'kg',
        planName: 'Push',
      ),
    );
    Finder inWeek(int n, Finder finder) => find.descendant(
      of: find.byKey(ValueKey('review-week-$n')),
      matching: finder,
    );

    for (final count in const [5, 12, 52]) {
      testWidgets('a $count-week review lays out at 360dp', (tester) async {
        final weeks = [
          for (var n = 1; n <= count; n++)
            ReviewWeek(
              number: n,
              program: WeekProgram(
                focus: n.isEven ? 'Peaking' : null,
                loadPercent: 5,
              ),
              session: n <= count - 2 ? log('this-$n') : null,
              sets: 10,
              volume: 1100,
              bests: {bench: 115},
              equivalent: before(n),
            ),
        ];
        await open(tester, weeks);
        expect(tester.takeException(), isNull);
        // A long focus fits its column rather than ending in an ellipsis.
        final focus = tester.renderObject<RenderParagraph>(
          inWeek(2, find.text('Peaking')),
        );
        expect(focus.didExceedMaxLines, isFalse);
        // The first and last weeks are always numbered under the chart.
        final chart = find.bySemanticsLabel(RegExp('^Volume by week'));
        Finder label(int n) =>
            find.descendant(of: chart, matching: find.text('$n'));
        expect(label(1), findsOneWidget);
        expect(label(count), findsOneWidget);
        if (count == 52) expect(label(2), findsNothing);
        // Labels under the chart never overlap.
        final labels = [
          for (var n = 1; n <= count; n++)
            if (label(n).evaluate().isNotEmpty) tester.getRect(label(n)),
        ];
        for (var i = 1; i < labels.length; i++) {
          expect(labels[i].left, greaterThan(labels[i - 1].right));
        }
      });
    }

    testWidgets('no lift stronger is quiet, without the trend mark', (
      tester,
    ) async {
      await open(tester, [
        ReviewWeek(
          number: 1,
          session: log('this-1'),
          sets: 10,
          volume: 900,
          bests: {bench: 100},
          equivalent: before(1),
        ),
      ]);
      expect(inWeek(1, find.text('0 of 1')), findsOneWidget);
      expect(find.byIcon(LucideIcons.trendingUp), findsNothing);
    });

    testWidgets('a week not reached yet is to come, a skipped one not logged', (
      tester,
    ) async {
      ReviewWeek logged(int n) => ReviewWeek(
        number: n,
        session: log('this-$n'),
        sets: 10,
        volume: 1100,
        equivalent: before(n),
      );
      await open(tester, [
        logged(1),
        ReviewWeek(number: 2, equivalent: before(2)),
        logged(3),
        ReviewWeek(number: 4, equivalent: before(4)),
      ]);
      expect(inWeek(2, find.text('Not logged')), findsOneWidget);
      expect(inWeek(4, find.text('To come')), findsOneWidget);
      expect(inWeek(4, find.text('was 1.2 t')), findsOneWidget);
      expect(find.text('To come'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp(r'^Week 4\. To come\. Block a')),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(RegExp(r'^Week 2\. Not logged\. Block a')),
        findsOneWidget,
      );
    });
  });
}
