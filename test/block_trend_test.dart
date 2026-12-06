import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/theme/motion.dart';
import 'package:gymapp/theme/radii.dart';
import 'package:gymapp/widgets/statistics/block_statistics.dart';
import 'package:gymapp/widgets/statistics/block_trend.dart';
import 'package:gymapp/widgets/statistics/trend_line.dart';

import 'support/test_fonts.dart';

BlockStatistics block(
  int i, {
  bool zero = false,
  bool noWeeks = false,
  bool longName = false,
}) => BlockStatistics(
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
      noWeeks
          ? []
          : [
            for (var n = 1; n <= 2; n++)
              BlockWeekStatistics(
                weekId: '$i-$n',
                number: n,
                workouts: zero ? 0 : 2,
                sets: zero ? 0 : (i + 1) * 10,
                volumeLoad: zero ? 0 : (i + 1) * 500,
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
  latestWeekId: noWeeks ? null : '$i-2',
  gains:
      zero
          ? []
          : [
            LiftGain(exerciseName: 'Bench press', start: 80, end: 90 + i * 2.5),
          ],
);

void main() {
  setUpAll(loadTestFonts);

  Widget host(
    List<BlockStatistics> blocks, {
    double scale = 1,
    Brightness brightness = Brightness.light,
    String unit = 'kg',
  }) {
    var selected = blocks.last;
    return MaterialApp(
      theme: buildTheme(const Color(0xFF41B9B9), brightness),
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
    'long block timelines browse, select and retain position across measures',
    (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(host([for (var i = 0; i < 10; i++) block(i)]));
      await tester.pumpAndSettle();
      final plot = find.byKey(const ValueKey('block-trend-scroll'));
      final scrollable = find.descendant(
        of: plot,
        matching: find.byType(Scrollable),
      );
      final position = tester.state<ScrollableState>(scrollable).position;
      expect(position.pixels, 0);
      expect(find.text('5,000 kg'), findsOneWidget);
      await tester.drag(plot, const Offset(400, 0));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));
      await tester.tap(find.byKey(const ValueKey('block-point-4')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('block-overview-name')))
            .data,
        'Block 5',
      );
      expect(find.text('2,500 kg'), findsOneWidget);
      final offset = position.pixels;
      await tester.tap(
        find.byKey(ValueKey('block-measure-${BlockTrendMeasure.records}')),
      );
      // The new line arrives where the old one was being read, from its
      // first frame, and stays there once the old one has gone.
      await tester.pump();
      for (final state in tester.stateList<ScrollableState>(scrollable)) {
        expect(state.position.pixels, offset);
      }
      await tester.pumpAndSettle();
      expect(tester.state<ScrollableState>(scrollable).position.pixels, offset);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('block-trend-value')))
            .data,
        '5',
      );
      final point = tester.getSemantics(
        find.byKey(const ValueKey('block-point-4')),
      );
      expect(point.label, contains('Records, 5, per trained week'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'units and averaging stay explicit; weeks and gains reveal exact details',
    (tester) async {
      tester.view.physicalSize = const Size(390, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(host([block(0)], unit: 'lbs'));
      await tester.pumpAndSettle();
      // Volume per trained week reads to the whole pound: an average of
      // weight × reps claims nothing finer.
      expect(find.text('1,102 lbs'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('block-basis')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Block total'));
      await tester.pumpAndSettle();
      // The block total now reads the same in the readout and the totals.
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
      // The endpoints are estimated 1RMs: one decimal, not quarter pounds.
      expect(find.text('176.4 lbs to 198.4 lbs'), findsOneWidget);
      await tester.tap(gain);
      // The endpoints fold away before they leave the tree.
      await tester.pumpAndSettle();
      expect(find.text('176.4 lbs to 198.4 lbs'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  group('one bar per block', () {
    Widget chart(
      List<BlockStatistics> blocks, {
      String selected = '1',
      BlockTrendMeasure measure = BlockTrendMeasure.volume,
      bool reduced = false,
    }) => MaterialApp(
      theme: buildTheme(const Color(0xFF41B9B9), Brightness.light),
      home: Builder(
        builder:
            (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
              child: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.all(24),
                  child: BlockTrendChart(
                    blocks: blocks,
                    selectedId: selected,
                    measure: measure,
                    perWeek: true,
                    weightUnit: 'kg',
                    onSelect: (_) {},
                  ),
                ),
              ),
            ),
      ),
    );

    Finder bar(String id) => find.byKey(ValueKey('block-bar-$id'));
    double heightOf(WidgetTester tester, String id) =>
        tester.getSize(bar(id)).height;

    testWidgets('from a zero baseline, the selection in the accent fill', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(chart([block(0), block(1)]));
      await tester.pumpAndSettle();
      final context = tester.element(bar('0'));
      // Volume per trained week: 500 and 1,000 kg under a 1,500 kg guide.
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('block-trend-top'))).data,
        '1,500 kg',
      );
      expect(heightOf(tester, '0'), closeTo(176 / 3, 0.01));
      expect(heightOf(tester, '1'), closeTo(176 * 2 / 3, 0.01));
      // Both bars stand on the same baseline.
      expect(
        tester.getBottomLeft(bar('0')).dy,
        tester.getBottomLeft(bar('1')).dy,
      );
      BoxDecoration decoration(String id) =>
          tester.widget<AnimatedContainer>(bar(id)).decoration!
              as BoxDecoration;
      expect(decoration('1').color, accentFillColor(context));
      expect(decoration('0').color, accentDimColor(context));
      expect(decoration('0').borderRadius, AppRadius.barCap);
      // No line or area is drawn any more.
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint && widget.painter is TrendLinePainter,
        ),
        findsNothing,
      );
      // Each bar's target is a full block slot.
      for (final id in ['0', '1']) {
        final target = tester.getSize(find.byKey(ValueKey('block-point-$id')));
        expect(target.width, greaterThanOrEqualTo(48));
        expect(target.height, greaterThanOrEqualTo(48));
      }
      final semantics = tester.getSemantics(
        find.byKey(const ValueKey('block-point-0')),
      );
      expect(semantics.label, 'Block 1, Volume, 500 kg, per trained week');
      bool? selected(String id) =>
          tester
              .widget<Semantics>(
                find
                    .ancestor(
                      of: find.byKey(ValueKey('block-point-$id')),
                      matching: find.byType(Semantics),
                    )
                    .first,
              )
              .properties
              .selected;
      expect(selected('0'), isFalse);
      expect(selected('1'), isTrue);
    });

    testWidgets('bars ease to new values; a new block grows from zero', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(chart([block(0), block(1)]));
      await tester.pumpAndSettle();
      final before = heightOf(tester, '0');
      // A third block joins, raising the guide: block 1 eases down and
      // block 3 grows in.
      await tester.pumpWidget(chart([block(0), block(1), block(2)]));
      await tester.pump();
      expect(heightOf(tester, '0'), closeTo(before, 0.01));
      expect(heightOf(tester, '2'), lessThan(1));
      await tester.pump(AppMotion.long ~/ 2);
      expect(heightOf(tester, '0'), lessThan(before));
      expect(heightOf(tester, '2'), greaterThan(0));
      await tester.pumpAndSettle();
      // 500 kg under a 2,000 kg guide.
      expect(heightOf(tester, '0'), closeTo(44, 0.01));
    });

    testWidgets('under reduced motion bars change at once', (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(chart([block(0), block(1)], reduced: true));
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        chart([block(0), block(1), block(2)], reduced: true),
      );
      await tester.pump();
      expect(heightOf(tester, '0'), closeTo(44, 0.01));
      expect(heightOf(tester, '2'), closeTo(132, 0.01));
    });
  });

  testWidgets(
    'single, flat and empty-workload blocks handle small screens and 2x text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final brightness in Brightness.values) {
        for (final scale in [1.0, 2.0]) {
          for (final data in [
            [block(0, zero: true, noWeeks: true)],
            [block(0), block(0).copyForTest('other')],
            [block(0, longName: true)],
          ]) {
            await tester.pumpWidget(
              host(data, brightness: brightness, scale: scale),
            );
            await tester.pumpAndSettle();
            expect(
              tester.takeException(),
              isNull,
              reason: '$brightness $scale',
            );
            expect(find.textContaining('NaN'), findsNothing);
            await tester.pumpWidget(const SizedBox.shrink());
          }
        }
      }
    },
  );
}

extension on BlockStatistics {
  BlockStatistics copyForTest(String id) => BlockStatistics(
    block: this.block.copyWith(id: id, name: 'Another block'),
    weeks: weeks,
    workouts: workouts,
    sets: sets,
    volumeLoad: volumeLoad,
    records: records,
    firstDate: firstDate,
    lastDate: lastDate,
    latestWeekId: latestWeekId,
    gains: gains,
  );
}
