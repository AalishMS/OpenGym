import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/statistics/block_statistics.dart';

import 'support/test_fonts.dart';

BlockStatistics block(int i, {bool zero = false, bool longName = false}) =>
    BlockStatistics(
      block: TrainingBlock(
        id: '$i',
        splitId: 'test',
        name:
            longName
                ? 'Progressive strength and conditioning block ${i + 1}'
                : 'Block ${i + 1}',
        position: i,
        createdAt: DateTime(2026),
        plannedWeekCount: 4,
      ),
      weeks:
          zero
              ? []
              : [
                for (var n = 1; n <= 2; n++)
                  BlockWeekStatistics(
                    weekId: '$i-$n',
                    number: n,
                    workouts: 2,
                    sets: (i + 1) * 10,
                    volumeLoad: (i + 1) * 500,
                  ),
                const BlockWeekStatistics(weekId: null, number: 3),
                const BlockWeekStatistics(weekId: null, number: 4),
              ],
      workouts: zero ? 0 : 4,
      sets: zero ? 0 : (i + 1) * 20,
      volumeLoad: zero ? 0 : (i + 1) * 1000,
      records: zero ? 0 : (i + 1) * 2,
      firstDate: DateTime(2026, 1, 1),
      lastDate: DateTime(2026, 1, 14),
      latestWeekId: zero ? null : '$i-2',
      gains:
          zero
              ? []
              : [
                LiftGain(
                  exerciseName: 'Bench press',
                  start: 80,
                  end: 90 + i * 2.5,
                ),
              ],
    );

void main() {
  setUpAll(loadTestFonts);

  Widget host(
    List<BlockStatistics> blocks, {
    double scale = 1,
    String unit = 'kg',
  }) {
    var selected = blocks.last;
    return MaterialApp(
      theme: buildTheme(const Color(0xFF41B9B9), Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Scaffold(
          body: StatefulBuilder(
            builder:
                (context, setState) => SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: BlockOverview(
                    blocks: blocks,
                    selected: selected,
                    currentBlockId: blocks.last.block.id,
                    weightUnit: unit,
                    onSelect:
                        (id) => setState(
                          () =>
                              selected = blocks.firstWhere(
                                (block) => block.block.id == id,
                              ),
                        ),
                  ),
                ),
          ),
        ),
      ),
    );
  }

  testWidgets(
    'units and averaging stay explicit; weeks and gains reveal exact details',
    (tester) async {
      tester.view.physicalSize = const Size(390, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(host([block(0)], unit: 'lbs'));
      await tester.pumpAndSettle();
      expect(find.text('1,102 lbs'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('block-basis')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Block total'));
      await tester.pumpAndSettle();
      expect(find.text('2,205 lbs'), findsNWidgets(2));
      final week = find.byKey(const ValueKey('block-week-3'));
      await tester.ensureVisible(week);
      await tester.tap(week);
      await tester.pump();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('block-week-readout')))
            .data,
        'Week 3  /  Not started',
      );
      final gain = find.byKey(const ValueKey('block-gain-Bench press'));
      await tester.ensureVisible(gain);
      await tester.tap(gain);
      await tester.pumpAndSettle();
      expect(find.text('176.4 lbs to 198.4 lbs'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('empty and long-named blocks fit a small screen at large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final data in [block(0, zero: true), block(0, longName: true)]) {
      await tester.pumpWidget(host([data], scale: 2));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('NaN'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
