import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/workout/exercise_card.dart';
import 'package:gymapp/widgets/workout/workout_save_status.dart';

import 'support/accessibility_harness.dart';
import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';

/// What a screen reader is told in the workout flow: one clear name per
/// control, a value where there is one, and nothing said twice.
void main() {
  final harness = HiveTestHarness();
  setUpAll(a11ySetUpAll);
  setUp(harness.open);

  SemanticsData dataOf(WidgetTester tester, Finder finder) =>
      tester.getSemantics(finder).getSemanticsData();

  /// Every node whose label is exactly [label]. More than one means the
  /// control is announced twice.
  List<SemanticsNode> named(WidgetTester tester, Pattern label) =>
      find.semantics.byLabel(label).evaluate().toList();

  Future<void> pumpLog(WidgetTester tester) async {
    final plan = await seedAccessibilityData(tester, harness);
    await pumpAccessibleScreen(tester, WorkoutScreen(plan: plan, planIndex: 0));
  }

  a11yTest(harness, 'a set row reads as one summary, then its cells', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpLog(tester);

    final row = dataOf(
      tester,
      find.byKey(const ValueKey('set_entry_row_1')).first,
    );
    // Number, weight with its unit, reps, effort and what it was last time.
    expect(
      row.label,
      'Set 2, 82.5 kilograms, 6 reps, RPE 9\nPrevious set 2: 82.5 × 6',
    );
    // A set with no effort says nothing about effort.
    expect(
      dataOf(tester, find.byKey(const ValueKey('set_entry_row_2')).first).label,
      startsWith('Set 3, 100.5 kilograms, 12 reps\n'),
    );

    // Its cells are the controls, each naming its set and column.
    final weight = dataOf(tester, find.bySemanticsLabel('Set 2 Kg').first);
    expect(weight.value, '82.5 kilograms');
    expect(weight.hint, 'Opens the keypad');
    expect(weight.flagsCollection.isButton, isTrue);
    expect(weight.hasAction(SemanticsAction.tap), isTrue);
    expect(
      dataOf(tester, find.bySemanticsLabel('Set 2 Reps').first).value,
      '6 repetitions',
    );
    expect(
      dataOf(tester, find.bySemanticsLabel('Set 2 RPE').first).value,
      '9 out of 10',
    );
    expect(
      dataOf(tester, find.bySemanticsLabel('Set 3 RPE').first).value,
      'Not set',
    );

    // The row's own actions: Delete set. The bare number, the dash and the
    // column header are not separate stops.
    final actions =
        row.customSemanticsActionIds!
            .map((id) => CustomSemanticsAction.getAction(id)!.label)
            .toList();
    expect(actions, ['Delete set']);
    expect(named(tester, RegExp(r'^(Set|Previous|Kg|Reps|RPE)$')), isEmpty);
    expect(named(tester, RegExp(r'Bench Press.*(Kg|Reps)')), isEmpty);
    semantics.dispose();
  });

  testWidgets('a record is part of its row, said once', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ExerciseCard(
              exercise: Exercise(
                name: 'Barbell bench press',
                sets: [gym.Set(weight: 100, reps: 5, rpe: 8)],
              ),
              exerciseIndex: 0,
              accent: const Color(0xFF00A8FF),
              recordSetIndexes: const {0},
              onSetRpeChanged: (_, __, ___) {},
              onAddSet: (_) {},
              onDeleteSet: (_, __) {},
              onAddNote: (_) {},
              onRename: (_) {},
              onDeleteExercise: (_) {},
            ),
          ),
        ),
      ),
    );
    expect(
      dataOf(tester, find.byKey(const ValueKey('set_entry_row_0'))).label,
      'Set 1, 100 kilograms, 5 reps, RPE 8, Personal record',
    );
    expect(
      named(tester, RegExp('^(PR|Personal record)')),
      isEmpty,
      reason: 'the record is part of the row, not a stop of its own',
    );
    semantics.dispose();
  });

  a11yTest(harness, 'the exercise name is its own heading and menu', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpLog(tester);
    final heading = named(tester, 'Bench Press').single.getSemanticsData();
    expect(heading.flagsCollection.isHeader, isTrue);
    final menu = find.byTooltip('Exercise actions for Bench Press');
    expect(dataOf(tester, menu).flagsCollection.isButton, isTrue);
    expect(dataOf(tester, menu).tooltip, 'Exercise actions for Bench Press');
    // Screen readers reorder from the menu, so the drag hint is not a stop.
    expect(named(tester, 'Hold and drag to reorder'), isEmpty);
    expect(
      find.semantics
          .byPredicate((n) => n.tooltip == 'Hold and drag to reorder')
          .evaluate(),
      isEmpty,
    );
    semantics.dispose();
  });

  a11yTest(harness, 'the keypad names every key once', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpLog(tester);
    await tester.tap(find.bySemanticsLabel('Set 1 Kg').first);
    await pumpWithStorage(tester);

    // The cell being edited is the live region and says what is selected.
    final editing = dataOf(tester, find.bySemanticsLabel('Set 1 Kg').first);
    expect(editing.flagsCollection.isSelected, Tristate.isTrue);
    expect(editing.flagsCollection.isLiveRegion, isTrue);

    for (final label in [
      '+2.5 kilograms',
      '−2.5 kilograms',
      '+1 kilograms',
      '−1 kilograms',
      'Decimal point',
      'Delete digit',
      'Next',
      'Hide keypad',
      'Close keypad',
      'Copy to set 2',
    ]) {
      final nodes = named(tester, label);
      expect(nodes, hasLength(1), reason: '"$label" is read once');
      final data = nodes.single.getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue, reason: label);
      expect(data.hasAction(SemanticsAction.tap), isTrue, reason: label);
    }
    expect(
      dataOf(tester, find.bySemanticsLabel('Delete digit')).hint,
      'Long press to clear',
    );
    expect(dataOf(tester, find.bySemanticsLabel('Next')).hint, 'Moves to reps');
    // Digits are named by their figure, once.
    for (final digit in '0123456789'.split('')) {
      expect(named(tester, digit), hasLength(1), reason: 'key $digit');
    }
    // RPE is a key that says whether it is the chosen field.
    final rpe = dataOf(tester, find.bySemanticsLabel('RPE').first);
    expect(rpe.flagsCollection.isButton, isTrue);
    expect(rpe.flagsCollection.isSelected, Tristate.isFalse);
    await tester.tap(find.bySemanticsLabel('RPE').first);
    await pumpWithStorage(tester);
    expect(
      dataOf(
        tester,
        find.bySemanticsLabel('RPE').first,
      ).flagsCollection.isSelected,
      Tristate.isTrue,
    );
    // RPE takes no steps, and its keys say so rather than doing nothing.
    expect(
      dataOf(
        tester,
        find.bySemanticsLabel('+2.5 kilograms'),
      ).flagsCollection.isEnabled,
      Tristate.isFalse,
    );
    semantics.dispose();
  });

  a11yTest(harness, 'the header names the clock and its state', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpLog(tester);
    // Before Start: one Start control, named in full, with no Finish yet.
    expect(named(tester, 'Start workout'), hasLength(1));
    expect(named(tester, 'Finish workout'), isEmpty);
    expect(named(tester, 'Start'), isEmpty);
    // The block and week read as words, not as a dot.
    expect(named(tester, RegExp('Block 1, Week')), isNotEmpty);
    // The plan's colour mark is not a stop beside its name.
    expect(named(tester, RegExp('plan marker')), isEmpty);

    await tester.tap(find.bySemanticsLabel('Start workout'));
    await pumpWithStorage(tester);
    expect(named(tester, 'Pause workout'), hasLength(1));
    expect(named(tester, 'Finish workout'), hasLength(1));
    expect(named(tester, RegExp('Elapsed time ')), hasLength(1));

    await tester.tap(find.bySemanticsLabel('Pause workout'));
    await pumpWithStorage(tester);
    expect(named(tester, 'Resume workout'), hasLength(1));
    expect(named(tester, RegExp('Paused at ')), hasLength(1));
    semantics.dispose();
  });

  a11yTest(harness, 'plan tabs and the week bar say what is chosen', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpLog(tester);
    final chosen = named(tester, 'Push day').firstWhere(
      (node) =>
          node.getSemanticsData().flagsCollection.isSelected == Tristate.isTrue,
    );
    expect(
      chosen.getSemanticsData().flagsCollection.isSelected,
      Tristate.isTrue,
    );
    final other = named(tester, 'Pull day').single.getSemanticsData();
    expect(other.flagsCollection.isButton, isTrue);
    expect(other.flagsCollection.isSelected, Tristate.isFalse);
    expect(other.hasAction(SemanticsAction.tap), isTrue);

    final block = dataOf(tester, find.bySemanticsLabel('Block 1'));
    expect(block.flagsCollection.isButton, isTrue);
    expect(block.hint, 'Opens the block menu');
    final week = named(tester, 'Week 2').single.getSemanticsData();
    expect(week.flagsCollection.isButton, isTrue);
    expect(week.flagsCollection.isSelected, Tristate.isTrue);
    expect(week.value, 'Current week');
    expect(
      named(
        tester,
        'Week 1',
      ).single.getSemanticsData().flagsCollection.isButton,
      isTrue,
    );
    expect(
      dataOf(tester, find.byTooltip('Add week')).flagsCollection.isButton,
      isTrue,
    );
    expect(
      dataOf(tester, find.byTooltip('Back')).flagsCollection.isButton,
      isTrue,
    );
    semantics.dispose();
  });

  testWidgets('saving and a failed save are announced', (tester) async {
    final semantics = tester.ensureSemantics();
    var retried = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
        home: Scaffold(
          body: Column(
            children: [
              const WorkoutProgressLine(label: 'Saving workout', hidden: false),
              WorkoutSaveErrorLine(
                open: true,
                message: "Workout wasn't saved.",
                onRetry: () => retried++,
                hidden: false,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    for (final text in ['Saving workout', "Workout wasn't saved."]) {
      final node = named(tester, text).single.getSemanticsData();
      expect(node.flagsCollection.isLiveRegion, isTrue, reason: text);
    }
    final retry = named(tester, 'Retry').single.getSemanticsData();
    expect(retry.flagsCollection.isButton, isTrue);
    tester.semantics.tap(find.semantics.byLabel('Retry'));
    expect(retried, 1);
    semantics.dispose();
  });
}
