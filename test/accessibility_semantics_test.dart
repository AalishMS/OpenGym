import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/utils/plan_stats.dart';
import 'package:gymapp/widgets/dashboard/plan_status_tile.dart';
import 'package:gymapp/widgets/segment_track.dart';
import 'package:gymapp/widgets/statistics/statistics_controls.dart';
import 'package:gymapp/widgets/workout/set_entry_table.dart';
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

    // The row's own action, and nothing in it read a second time.
    final actions =
        row.customSemanticsActionIds!
            .map((id) => CustomSemanticsAction.getAction(id)!.label)
            .toList();
    expect(actions, ['Delete set']);
    expect(named(tester, RegExp(r'^(Set|Previous|Kg|Reps|RPE)$')), isEmpty);
    semantics.dispose();
  });

  a11yTest(harness, 'the keypad names every key once', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpLog(tester);
    await tester.tap(find.bySemanticsLabel('Set 1 Kg').first);
    await pumpWithStorage(tester);

    // The cell being edited is the live region and says it is selected.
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
    // Digits are named by their figure, once.
    for (final digit in '0123456789'.split('')) {
      expect(named(tester, digit), hasLength(1), reason: 'key $digit');
    }
    semantics.dispose();
  });

  a11yTest(harness, 'the header names the clock and its state', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpLog(tester);
    // Before Start: one Start control, named in full, with no Finish yet.
    expect(named(tester, 'Start workout'), hasLength(1));
    expect(named(tester, 'Finish workout'), isEmpty);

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
    expect(
      named(
        tester,
        'Push Day',
      ).map((node) => node.getSemanticsData().flagsCollection.isSelected),
      contains(Tristate.isTrue),
    );
    final other = named(tester, 'Pull Day').single.getSemanticsData();
    expect(other.flagsCollection.isButton, isTrue);
    expect(other.flagsCollection.isSelected, Tristate.isFalse);
    expect(other.hasAction(SemanticsAction.tap), isTrue);

    final week = named(tester, 'Week 2').single.getSemanticsData();
    expect(week.flagsCollection.isButton, isTrue);
    expect(week.flagsCollection.isSelected, Tristate.isTrue);
    expect(week.value, 'Current week');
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
              const WorkoutProgressLine(label: 'Saving workout'),
              WorkoutSaveErrorLine(
                open: true,
                message: "Workout wasn't saved.",
                onRetry: () => retried++,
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

  Widget tableHost(Widget table) => MaterialApp(
    theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
    home: Scaffold(
      body: SingleChildScrollView(child: SizedBox(width: 500, child: table)),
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
    'hardware typing validates values, announces changes, and stays scoped',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final changes = <(double?, int)>[];
      final rpes = <int?>[];
      var finishes = 0;
      await tester.pumpWidget(
        tableHost(
          SetEntryTable(
            sets: const [SetEntry(weight: 70, reps: 8, rpe: 7)],
            onChanged: (_, weight, reps) => changes.add((weight, reps)),
            onRpeChanged: (_, rpe) => rpes.add(rpe),
            onEntryFinished: () => finishes++,
          ),
        ),
      );
      await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
      await tester.pumpAndSettle();
      Future<void> key(LogicalKeyboardKey value, {String? character}) async {
        await tester.sendKeyEvent(value, character: character);
        await tester.pumpAndSettle();
      }

      await key(LogicalKeyboardKey.numpad5);
      await key(LogicalKeyboardKey.numpad0);
      await key(LogicalKeyboardKey.numpadDecimal);
      await key(LogicalKeyboardKey.digit2, character: '2');
      await key(LogicalKeyboardKey.digit5, character: '5');
      await key(LogicalKeyboardKey.digit9, character: '9');
      expect(changes.last, (50.25, 8));
      expect(
        tester
            .getSemantics(find.bySemanticsLabel('Set 1 Kg').last)
            .getSemanticsData()
            .value,
        '50.25 kilograms',
      );
      await key(LogicalKeyboardKey.backspace);
      expect(changes.last, (50.2, 8));
      await key(LogicalKeyboardKey.enter);
      await key(LogicalKeyboardKey.digit1, character: '1');
      await key(LogicalKeyboardKey.period, character: '.');
      await key(LogicalKeyboardKey.digit2, character: '2');
      expect(changes.last, (50.2, 12));
      expect(
        tester
            .getSemantics(find.bySemanticsLabel('Set 1 Reps').last)
            .getSemanticsData()
            .value,
        '12 repetitions',
      );
      await tester.tap(find.text('RPE').last);
      await tester.pumpAndSettle();
      await key(LogicalKeyboardKey.digit1, character: '1');
      await key(LogicalKeyboardKey.digit0, character: '0');
      await key(LogicalKeyboardKey.digit7, character: '7');
      expect(rpes, [1, 10, 7]);
      await key(LogicalKeyboardKey.delete);
      expect(rpes.last, isNull);
      expect(
        tester
            .getSemantics(find.bySemanticsLabel('Set 1 RPE'))
            .getSemanticsData()
            .value,
        'Not set',
      );
      await key(LogicalKeyboardKey.escape);
      expect(find.byType(BottomSheet), findsNothing);
      expect(finishes, 1);
      final count = changes.length;
      await key(LogicalKeyboardKey.digit9, character: '9');
      expect(changes.length, count);
      await tester.tap(find.bySemanticsLabel('Set 1 Reps'));
      await tester.pumpAndSettle();
      await key(LogicalKeyboardKey.digit6, character: '6');
      // The set is rated, so Enter passes its RPE before it closes.
      await key(LogicalKeyboardKey.numpadEnter);
      expect(finishes, 1);
      await key(LogicalKeyboardKey.numpadEnter);
      expect(find.byType(BottomSheet), findsNothing);
      expect(finishes, 2);
      semantics.dispose();
    },
  );

  testWidgets('a segment, a pill and a plan row act on a tap from a screen '
      'reader', (tester) async {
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
    tester.semantics.tap(find.semantics.byLabel('Pounds'));
    tester.semantics.tap(find.semantics.byLabel('Sets'));
    tester.semantics.tap(find.semantics.byLabel(RegExp('^Workout 1 of 1')));
    await tester.pumpAndSettle();
    expect(unit, 'lbs');
    expect(measure, 'Sets');
    expect(opened, ['push']);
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
