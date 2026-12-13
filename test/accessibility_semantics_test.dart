import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/utils/plan_stats.dart';
import 'package:gymapp/widgets/dashboard/plan_status_tile.dart';
import 'package:gymapp/widgets/segment_track.dart';
import 'package:gymapp/widgets/statistics/statistics_controls.dart';
import 'package:gymapp/widgets/underline_tab_strip.dart';
import 'package:gymapp/widgets/workout/exercise_card.dart';
import 'package:gymapp/widgets/workout/set_entry_table.dart';
import 'package:gymapp/widgets/workout/training_block_strip.dart';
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
      'Set 2, not done yet, 82.5 kilograms, 6 reps, RPE 9\nPrevious set 2: 82.5 × 6',
    );
    // A set with no effort says nothing about effort.
    expect(
      dataOf(tester, find.byKey(const ValueKey('set_entry_row_2')).first).label,
      startsWith('Set 3, not done yet, 100.5 kilograms, 12 reps\n'),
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
              onSetRpeChanged: (_, _, _) {},
              onAddSet: (_) {},
              onDeleteSet: (_, _) {},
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
      'Set 1, 100 kilograms, 5 reps, RPE 8, personal record',
    );
    expect(
      named(tester, RegExp('^(PR|[Pp]ersonal record)')),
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
      // The workout's keypad shows plates where others hide the keys.
      'Plates',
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
    expect(
      dataOf(tester, find.bySemanticsLabel('Plates')).hint,
      'Shows the plates for this set',
    );
    expect(named(tester, 'Hide keypad'), isEmpty);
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
    // The stored names are 'Push day' and 'Pull day'; tabs show title case.
    final chosen = named(tester, 'Push Day').firstWhere(
      (node) =>
          node.getSemanticsData().flagsCollection.isSelected == Tristate.isTrue,
    );
    expect(
      chosen.getSemanticsData().flagsCollection.isSelected,
      Tristate.isTrue,
    );
    final other = named(tester, 'Pull Day').single.getSemanticsData();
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

  Widget tableHost(Widget table, {double width = 500}) => MaterialApp(
    theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
    home: Scaffold(
      body: SingleChildScrollView(child: SizedBox(width: width, child: table)),
    ),
  );

  String rowLabel(WidgetTester tester, int index) =>
      dataOf(tester, find.byKey(ValueKey('set_entry_row_$index'))).label;

  testWidgets('row summaries speak units, assistance, bodyweight and gaps', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    Future<void> pumpTable({
      String unit = 'kg',
      bool timed = false,
      required List<SetEntry> sets,
    }) async {
      await tester.pumpWidget(
        tableHost(
          SetEntryTable(
            continuousLog: true,
            weightUnit: unit,
            isTimed: timed,
            sets: sets,
            onChanged: (_, _, _) {},
            onRpeChanged: (_, _) {},
            onDelete: (_) {},
          ),
        ),
      );
    }

    // Pounds: storage is kilograms; the row speaks the unit it shows.
    await pumpTable(
      unit: 'lbs',
      sets: const [SetEntry(weight: 45.359237, reps: 8, rpe: 7)],
    );
    expect(rowLabel(tester, 0), 'Set 1, 100 pounds, 8 reps, RPE 7');
    expect(
      dataOf(tester, find.bySemanticsLabel('Set 1 Lbs')).value,
      '100 pounds',
    );

    // Timed sets count seconds, and one is singular.
    await pumpTable(
      timed: true,
      sets: const [SetEntry(weight: 0, reps: 45), SetEntry(weight: 0, reps: 1)],
    );
    expect(rowLabel(tester, 0), 'Set 1, bodyweight, 45 seconds');
    expect(rowLabel(tester, 1), 'Set 2, bodyweight, 1 second');

    // Bodyweight, one rep, and a set with nothing entered.
    await pumpTable(
      sets: const [
        SetEntry(weight: 0, reps: 12),
        SetEntry(weight: 20, reps: 1),
        SetEntry(weight: 0, reps: 0),
      ],
    );
    expect(rowLabel(tester, 0), 'Set 1, bodyweight, 12 reps');
    expect(rowLabel(tester, 1), 'Set 2, 20 kilograms, 1 rep');
    expect(rowLabel(tester, 2), 'Set 3, empty');

    // Assistance is stored negative and never spoken with a minus.
    await pumpTable(sets: const [SetEntry(weight: -20, reps: 6, record: true)]);
    expect(
      rowLabel(tester, 0),
      'Set 1, 20 kilograms assist, 6 reps, personal record',
    );
    expect(
      dataOf(tester, find.bySemanticsLabel('Set 1 Kg')).value,
      '20 kilograms assist',
    );
    semantics.dispose();
  });

  testWidgets(
    'in History, the set number is its own button, apart from the row',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        tableHost(
          SetEntryTable(
            weightUnit: 'kg',
            sets: const [
              SetEntry(weight: 75, reps: 10, previous: '75 × 9'),
              SetEntry(weight: 80, reps: 8, previous: '77.5 × 8'),
            ],
            onChanged: (_, _, _) {},
            onRpeChanged: (_, _) {},
            onDelete: (_) {},
            onDetails: (_) {},
          ),
        ),
      );
      // The row is its summary and the previous set, and is not a button.
      final row = dataOf(tester, find.byKey(const ValueKey('set_entry_row_1')));
      expect(
        row.label,
        'Set 2, 80 kilograms, 8 reps\nPrevious set 2: 77.5 × 8',
      );
      expect(row.flagsCollection.isButton, isFalse);
      // The details control is a separate button node.
      final details = named(tester, 'Set 2 details');
      expect(details, hasLength(1));
      final data = details.single.getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(details.single.parent, isNot(same(null)));
      semantics.dispose();
    },
  );

  testWidgets('tabs expose tap and long press, and a disabled tab says so', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
        home: Scaffold(
          body: UnderlineTabStrip(
            rule: StripRule.bottom,
            height: 48,
            color: const Color(0xFF00A8FF),
            selectedIndex: 0,
            tabs: [
              const UnderlineTabData(label: 'Push day'),
              UnderlineTabData(
                label: 'Pull day',
                onTap: () {},
                onLongPress: () {},
              ),
            ],
          ),
        ),
      ),
    );
    final pull = named(tester, 'Pull day').single.getSemanticsData();
    expect(pull.hasAction(SemanticsAction.tap), isTrue);
    expect(pull.hasAction(SemanticsAction.longPress), isTrue);
    expect(pull.flagsCollection.isButton, isTrue);
    // The tab already chosen has nothing to do.
    final push = named(tester, 'Push day').single.getSemanticsData();
    expect(push.hasAction(SemanticsAction.tap), isFalse);
    semantics.dispose();
  });

  testWidgets('a segment, a pill and a dashboard plan row act on a tap from '
      'a screen reader', (tester) async {
    final semantics = tester.ensureSemantics();
    var unit = 'kg';
    var measure = 'Volume';
    final opened = <String?>[];
    final plan = WorkoutPlan(id: 'push', name: 'Push day', exercises: []);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
        home: Scaffold(
          body: StatefulBuilder(
            builder:
                (context, setState) => Column(
                  children: [
                    SegmentTrack<String>(
                      values: const ['kg', 'lbs'],
                      selected: unit,
                      labelFor:
                          (value) => value == 'kg' ? 'Kilograms' : 'Pounds',
                      onSelected: (value) => setState(() => unit = value),
                    ),
                    ScrollingPills<String>(
                      values: const ['Volume', 'Sets'],
                      selected: measure,
                      labelFor: (value) => value,
                      onSelected: (value) => setState(() => measure = value),
                      keyPrefix: 'measure',
                    ),
                    PlanStatusTile(
                      stats: PlanStat.compute([plan], const []),
                      onOpen: (stat) => opened.add(stat.plan.id),
                    ),
                  ],
                ),
          ),
        ),
      ),
    );
    // The option already chosen has nothing to do.
    for (final chosen in ['Kilograms', 'Volume']) {
      final data = named(tester, chosen).single.getSemanticsData();
      expect(data.hasAction(SemanticsAction.tap), isFalse, reason: chosen);
    }
    for (final other in ['Pounds', 'Sets']) {
      final data = named(tester, other).single.getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue, reason: other);
      expect(data.hasAction(SemanticsAction.tap), isTrue, reason: other);
    }
    tester.semantics.tap(find.semantics.byLabel('Pounds'));
    tester.semantics.tap(find.semantics.byLabel('Sets'));
    tester.semantics.tap(find.semantics.byLabel(RegExp('^Workout 1 of 1')));
    await tester.pumpAndSettle();
    expect(unit, 'lbs');
    expect(measure, 'Sets');
    expect(opened, ['push']);
    semantics.dispose();
  });

  testWidgets('a week tab reads as disabled while the bar is', (tester) async {
    final semantics = tester.ensureSemantics();
    final block = TrainingBlock(
      id: 'b',
      splitId: 's',
      name: 'Block 1',
      position: 0,
      createdAt: DateTime(2026),
    );
    final weeks = {
      'b': [
        for (final n in [1, 2])
          TrainingWeek(
            id: 'w$n',
            splitId: 's',
            blockId: 'b',
            number: n,
            createdAt: DateTime(2026),
          ),
      ],
    };
    Future<void> pumpBar({required bool enabled}) => tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
        home: Scaffold(
          bottomNavigationBar: TrainingBlockStrip(
            blocks: [block],
            weeksByBlock: weeks,
            selectedWeekId: 'w1',
            enabled: enabled,
            onSelectWeek: (_) {},
            onSelectBlock: (_) {},
            onEditBlock: (_) {},
            onReorderBlocks: () {},
            onCreateBlock: () {},
            onAddWeek: (_) {},
          ),
        ),
      ),
    );
    await pumpBar(enabled: true);
    expect(
      named(
        tester,
        'Week 2',
      ).single.getSemanticsData().flagsCollection.isEnabled,
      Tristate.isTrue,
    );
    await pumpBar(enabled: false);
    final week = named(tester, 'Week 2').single.getSemanticsData();
    expect(week.flagsCollection.isEnabled, Tristate.isFalse);
    expect(week.flagsCollection.isButton, isTrue);
    semantics.dispose();
  });

  /// Everything the app tells a screen reader to say aloud, recorded from the
  /// platform channel.
  List<String> recordAnnouncements(WidgetTester tester) {
    final said = <String>[];
    tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<dynamic>(
      SystemChannels.accessibility,
      (message) async {
        final map = message as Map;
        if (map['type'] == 'announce') {
          said.add((map['data'] as Map)['message'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger
          .setMockDecodedMessageHandler<dynamic>(
            SystemChannels.accessibility,
            null,
          ),
    );
    return said;
  }

  a11yTest(
    harness,
    'finishing announces the logged workout once; reopening it is quiet',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final said = recordAnnouncements(tester);
      final plan = await seedAccessibilityData(tester, harness);
      await pumpAccessibleScreen(
        tester,
        WorkoutScreen(plan: plan, planIndex: 0),
      );
      await tester.tap(find.bySemanticsLabel('Start workout'));
      await pumpWithStorage(tester);
      expect(said, isEmpty, reason: 'starting says nothing extra');

      await tester.tap(find.bySemanticsLabel('Finish workout'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('finish-log')));
      await pumpWithStorage(tester);
      // The seeded block's last week: the one announcement says both.
      expect(said, ['Workout logged. Block complete.']);

      // Back on the log, the notice is on screen but is not a live region.
      await tester.tap(find.byKey(const ValueKey('summary-done')));
      await pumpWithStorage(tester);
      final notice = named(tester, RegExp('^Workout logged|^Block complete'));
      expect(notice, isNotEmpty);
      for (final node in notice) {
        expect(node.getSemanticsData().flagsCollection.isLiveRegion, isFalse);
      }

      // Opening the logged workout again announces nothing.
      said.clear();
      await pumpAccessibleScreen(
        tester,
        WorkoutScreen(plan: plan, planIndex: 0),
      );
      expect(said, isEmpty);
      semantics.dispose();
    },
  );
}
