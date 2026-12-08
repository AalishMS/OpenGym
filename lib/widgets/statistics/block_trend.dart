import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/statistics.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/motion.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../../utils/statistics_format.dart';
import '../motion/state_switcher.dart';
import '../own_scroll_controller.dart';
import 'trend_line.dart';

/// Presentation measures for the block timeline; persisted models stay unchanged.
enum BlockTrendMeasure { volume, sets, workouts, records }

extension BlockTrendMeasureValues on BlockTrendMeasure {
  String get label => switch (this) {
    BlockTrendMeasure.volume => 'Volume',
    BlockTrendMeasure.sets => 'Sets',
    BlockTrendMeasure.workouts => 'Workouts',
    BlockTrendMeasure.records => 'Records',
  };

  double valueFor(BlockStatistics block, {required bool perWeek}) {
    final total = switch (this) {
      BlockTrendMeasure.volume => block.volumeLoad,
      BlockTrendMeasure.sets => block.sets.toDouble(),
      BlockTrendMeasure.workouts => block.workouts.toDouble(),
      BlockTrendMeasure.records => block.records.toDouble(),
    };
    return perWeek
        ? (block.trainedWeeks == 0 ? 0 : total / block.trainedWeeks)
        : total;
  }

  /// The value as the readout, the chart's guide and the screen reader all
  /// say it: volume to the whole unit, counts with at most one decimal (an
  /// average per trained week can be a fraction).
  String format(double value, String unit) {
    if (this == BlockTrendMeasure.volume) return formatExactVolume(value, unit);
    return formatAnalyticsNumber(
      value,
      decimals: value == value.roundToDouble() ? 0 : 1,
    );
  }
}

/// The block order is the horizontal axis, one bar per block from a zero
/// baseline. Selection is shared with the block's
/// totals and weekly detail below; only the plot browses horizontally.
class BlockTrendChart extends StatefulWidget {
  final List<BlockStatistics> blocks;
  final String selectedId;
  final BlockTrendMeasure measure;
  final bool perWeek;
  final String weightUnit;
  final ValueChanged<String> onSelect;

  const BlockTrendChart({
    super.key,
    required this.blocks,
    required this.selectedId,
    required this.measure,
    required this.perWeek,
    required this.weightUnit,
    required this.onSelect,
  });

  @override
  State<BlockTrendChart> createState() => _BlockTrendChartState();
}

class _BlockTrendChartState extends State<BlockTrendChart> {
  /// The plot on show. A new measure or basis arrives as a new plot with its
  /// own controller, opened where this one was being read, so comparing an
  /// older block doesn't send the reader back to the newest.
  ScrollController? _shown;

  /// The blocks drawn last time, so a block that joins the plot grows from
  /// the baseline while the rest ease to their new heights. Null until the
  /// first build: bars loaded with the screen are simply there.
  Set<String>? _drawn;

  double get _shownOffset {
    final shown = _shown;
    return shown != null && shown.hasClients ? shown.offset : 0;
  }

  @override
  Widget build(BuildContext context) {
    final BlockTrendChart(
      :blocks,
      :selectedId,
      :measure,
      :perWeek,
      :weightUnit,
      :onSelect,
    ) = widget;
    if (blocks.isEmpty) return const SizedBox.shrink();
    final values = [
      for (final block in blocks) measure.valueFor(block, perWeek: perWeek),
    ];
    final selected = math.max(
      0,
      blocks.indexWhere((block) => block.block.id == selectedId),
    );
    // Round the top guide in the unit it is read in, so lbs gets round too.
    final ratio =
        measure == BlockTrendMeasure.volume
            ? displayWeight(1, weightUnit)
            : 1.0;
    final maximum =
        niceAxisCeiling(math.max(1.0, values.reduce(math.max) * 1.1) * ratio) /
        ratio;
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final axisStyle = AppTypography.figures(
      fontSize: AppFontSize.labelSmall,
      color: textSecondaryColor(context),
    );
    final drawn = _drawn;
    _drawn = {for (final block in blocks) block.block.id};
    return LayoutBuilder(
      builder: (context, constraints) {
        final visible = (constraints.maxWidth / (88 * scale)).floor().clamp(
          1,
          4,
        );
        final pitch = constraints.maxWidth / math.min(visible, blocks.length);
        final width = math.max(constraints.maxWidth, blocks.length * pitch);
        final barWidth = (pitch * 0.4).clamp(20.0, 40.0);
        const height = 176.0;
        final labelBand = 44 * scale;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              measure.format(maximum, weightUnit),
              key: const ValueKey('block-trend-top'),
              textAlign: TextAlign.right,
              style: axisStyle,
            ),
            const SizedBox(height: AppSpacing.sm),
            Stack(
              children: [
                // The guides stay put while the bars scroll over them: the
                // round top, the half and the zero baseline.
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: height + 1,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      for (var i = 0; i < 3; i++)
                        Container(height: 1, color: hairlineColor(context)),
                    ],
                  ),
                ),
                // A new measure or basis is a different set of bars, not the
                // same ones moved, so the plot crosses to it; picking a block
                // only moves the emphasis, in place.
                StateSwitcher(
                  child: OwnScrollController(
                    key: ValueKey('block-trend-$measure-$perWeek'),
                    // The offset is carried from plot to plot here; a stored
                    // one could be stale and would win over it.
                    keepScrollOffset: false,
                    initialScrollOffset: _shownOffset,
                    onAttach: (scroll) => _shown = scroll,
                    onDetach: (scroll) {
                      if (identical(_shown, scroll)) _shown = null;
                    },
                    builder:
                        (context, scroll) => SingleChildScrollView(
                          key: const ValueKey('block-trend-scroll'),
                          controller: scroll,
                          scrollDirection: Axis.horizontal,
                          reverse: true,
                          child: SizedBox(
                            width: width,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                for (var i = 0; i < blocks.length; i++)
                                  // Keyed by block, so a block keeps its
                                  // bar as the blocks around it change
                                  // and the bar eases rather than redraws.
                                  SizedBox(
                                    key: ValueKey(
                                      'block-slot-${blocks[i].block.id}',
                                    ),
                                    width: pitch,
                                    height: height + 1 + labelBand,
                                    child: Semantics(
                                      button: true,
                                      selected: i == selected,
                                      label:
                                          '${blocks[i].block.name}, ${measure.label}, '
                                          '${measure.format(values[i], weightUnit)}, '
                                          '${perWeek ? 'per trained week' : 'block total'}',
                                      excludeSemantics: true,
                                      child: InkWell(
                                        key: ValueKey(
                                          'block-point-${blocks[i].block.id}',
                                        ),
                                        borderRadius: AppRadius.control,
                                        onTap:
                                            () => onSelect(blocks[i].block.id),
                                        child: Column(
                                          children: [
                                            SizedBox(
                                              height: height,
                                              child: Align(
                                                alignment:
                                                    Alignment.bottomCenter,
                                                child: _BlockBar(
                                                  barKey: ValueKey(
                                                    'block-bar-${blocks[i].block.id}',
                                                  ),
                                                  width: barWidth,
                                                  height:
                                                      values[i] <= 0
                                                          ? 0
                                                          : math.max(
                                                            3,
                                                            values[i] /
                                                                maximum *
                                                                height,
                                                          ),
                                                  grow:
                                                      drawn != null &&
                                                      !drawn.contains(
                                                        blocks[i].block.id,
                                                      ),
                                                  selected: i == selected,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(height: 1),
                                            Expanded(
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.fromLTRB(
                                                      AppSpacing.sm,
                                                      AppSpacing.xs,
                                                      AppSpacing.sm,
                                                      AppSpacing.xs,
                                                    ),
                                                child: Text(
                                                  blocks[i].block.name,
                                                  textAlign: TextAlign.center,
                                                  maxLines: 2,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: Theme.of(
                                                    context,
                                                  ).textTheme.labelMedium?.copyWith(
                                                    color:
                                                        i == selected
                                                            ? textPrimaryColor(
                                                              context,
                                                            )
                                                            : textSecondaryColor(
                                                              context,
                                                            ),
                                                    fontWeight:
                                                        i == selected
                                                            ? FontWeight.w700
                                                            : FontWeight.w400,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                  ),
                ),
              ],
            ),
            if (blocks.length == 1)
              Text(
                'Your next logged block will extend this trend.',
                style: Theme.of(context).textTheme.bodySmall,
              )
            else if (blocks.length > visible)
              Text(
                'Swipe through blocks. Tap a bar to explore.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
        );
      },
    );
  }
}

/// One block's bar. Its height eases over [AppMotion.long] when the block's
/// value changes under the same measure, as Overview's weekly bars do, and a
/// block new to the plot grows from the baseline ([grow]). The selected
/// block's emphasis eases across over [AppMotion.quick]. The readout and the
/// semantics label carry the exact value from the first frame. Under reduced
/// motion it changes at once.
class _BlockBar extends StatelessWidget {
  final Key barKey;
  final double width;
  final double height;
  final bool grow;
  final bool selected;

  const _BlockBar({
    required this.barKey,
    required this.width,
    required this.height,
    required this.grow,
    required this.selected,
  });

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    // Only the first build reads `begin`; afterwards each new height eases
    // from wherever the bar is now.
    tween: Tween(begin: grow ? 0 : height, end: height),
    duration: AppMotion.of(context, AppMotion.long),
    curve: AppMotion.curve,
    builder:
        (context, value, child) =>
            SizedBox(width: width, height: value, child: child),
    child: AnimatedContainer(
      key: barKey,
      duration: AppMotion.of(context, AppMotion.quick),
      curve: AppMotion.curve,
      decoration: BoxDecoration(
        color: selected ? accentFillColor(context) : accentDimColor(context),
        borderRadius: AppRadius.barCap,
      ),
    ),
  );
}
