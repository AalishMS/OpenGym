import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/statistics.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../../utils/format.dart' show titleCase;
import '../../utils/statistics_format.dart';
import '../motion/state_switcher.dart';
import '../rolling_figure.dart';
import 'training_overview.dart';
import 'trend_line.dart';

/// A lift's selected value, plot and period summary on a single open canvas.
class StrengthTrend extends StatefulWidget {
  final ExerciseProgress progress;
  final ExerciseMetric metric;
  final String weightUnit;

  /// What the plot shows: the lift, period and measure. A new dataset starts
  /// at the latest workout, lands its figures at once and crosses the plot
  /// to the new line; the same dataset with new workouts updates in place.
  /// Defaults to [metric].
  final Object? dataset;

  const StrengthTrend({
    super.key,
    required this.progress,
    required this.metric,
    required this.weightUnit,
    this.dataset,
  });

  @override
  State<StrengthTrend> createState() => _StrengthTrendState();
}

class _StrengthTrendState extends State<StrengthTrend> {
  String? _sessionId;

  Object get _dataset => widget.dataset ?? widget.metric;

  @override
  void didUpdateWidget(StrengthTrend oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.dataset ?? oldWidget.metric) != _dataset) _sessionId = null;
  }

  @override
  Widget build(BuildContext context) {
    final points = widget.progress.points;
    if (points.isEmpty) return const SizedBox.shrink();
    final found = points.indexWhere((p) => p.session.id == _sessionId);
    final selected = found < 0 ? points.length - 1 : found;
    final point = points[selected];
    final raw = points.map((p) => p.value).toList();
    final high = raw.reduce(math.max);
    final fallback = widget.progress.fallback;
    // The plot's bounds are round in the unit they are read in, so pounds
    // get round figures too; seconds round to the clock and reps to whole
    // numbers.
    final weighted = progressValueIsWeight(widget.metric, fallback);
    final ratio = weighted ? displayWeight(1, widget.weightUnit) : 1.0;
    final shownLow = raw.reduce(math.min) * ratio;
    final shownHigh = high * ratio;
    final spread = math.max(
      shownHigh - shownLow,
      math.max(shownHigh * 0.12, 1.0),
    );
    final bounds = niceAxisBounds(
      math.max(0.0, shownLow - spread * 0.25),
      shownHigh + spread * 0.25,
      steps:
          fallback == ProgressFallback.bestTime
              ? AxisSteps.time
              : weighted
              ? AxisSteps.decimal
              : AxisSteps.whole,
    );
    final minimum = bounds.floor / ratio;
    final maximum = bounds.ceiling / ratio;
    final change = widget.progress.change;
    String value(double number) =>
    // A timed or bodyweight-only lift falls back to seconds or reps.
    formatProgressValue(number, widget.metric, fallback, widget.weightUnit);
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final dataset = _dataset;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          // Keyed by the dataset, so a figure from another lift, period or
          // measure lands at once instead of rolling from a value it isn't
          // comparable with. The key sits below this column's own children:
          // a keyed sibling would make the plot beside it rebuild from
          // scratch, and its cross would never play.
          child: Column(
            key: ValueKey(('readout', dataset)),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                selected == points.length - 1
                    ? 'Latest workout'
                    : 'Selected workout',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: AppSpacing.xs),
              RollingFigure(
                value(point.value),
                style: AppTypography.headlineFigures(
                  fontSize: AppFontSize.readout,
                  height: 1.15,
                  letterSpacing: -1.5,
                  fontWeight: FontWeight.w600,
                  color: textPrimaryColor(context),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '${formatStatisticsDate(point.session.date)} · ${titleCase(point.session.planName)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.xl),
        LayoutBuilder(
          builder: (context, constraints) {
            // Workouts sit apart in proportion to the time between them,
            // never closer than a full tap target; bunched workouts widen
            // the plot instead.
            final layout = timeSpacedCenters(
              [for (final point in points) point.session.date],
              viewport: constraints.maxWidth,
              minGap: 48 * scale,
            );
            final centers = layout.centers;
            final width = layout.width;
            const height = 180.0;
            // The baseline's label sits in a band of its own under the
            // plot, above the dates, so neither covers the other.
            final band = 18 * scale;
            final axisStyle = AppTypography.figures(
              fontSize: AppFontSize.labelSmall,
              color: textSecondaryColor(context),
            );
            final offsets = [
              for (var i = 0; i < points.length; i++)
                Offset(
                  centers[i],
                  height *
                      (1 - (points[i].value - minimum) / (maximum - minimum)),
                ),
            ];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // The measure is named by its picker above the readout. The
                // plot's round top and baseline are both labelled, since
                // its axis need not start at zero.
                Text(
                  value(maximum),
                  key: const ValueKey('strength-axis-top'),
                  textAlign: TextAlign.right,
                  style: axisStyle,
                ),
                const SizedBox(height: AppSpacing.sm),
                Stack(
                  children: [
                    // Another lift, period or measure is a different line, so
                    // the plot crosses to it rather than morphing.
                    StateSwitcher(
                      child: KeyedSubtree(
                        key: ValueKey(('plot', dataset)),
                        child: SingleChildScrollView(
                          key: const ValueKey('strength-timeline'),
                          scrollDirection: Axis.horizontal,
                          reverse: true,
                          child: SizedBox(
                            width: width,
                            height: height + band + 36 * scale,
                            child: Stack(
                              children: [
                                SizedBox(
                                  width: width,
                                  height: height,
                                  child: CustomPaint(
                                    painter: TrendLinePainter(
                                      points: offsets,
                                      selected: selected,
                                      ink: accentColor(context),
                                      wash: accentMutedColor(context),
                                      ground: backgroundColor(context),
                                      guide: hairlineColor(context),
                                    ),
                                  ),
                                ),
                                // Each target reaches halfway to its
                                // neighbours, so all are at least as wide
                                // as the closest two workouts are apart.
                                for (var i = 0; i < points.length; i++)
                                  Positioned(
                                    left:
                                        i == 0
                                            ? 0
                                            : (centers[i - 1] + centers[i]) / 2,
                                    right:
                                        i == points.length - 1
                                            ? 0
                                            : width -
                                                (centers[i] + centers[i + 1]) /
                                                    2,
                                    top: 0,
                                    bottom: 0,
                                    child: Semantics(
                                      button: true,
                                      selected: i == selected,
                                      label:
                                          '${formatStatisticsDate(points[i].session.date)}, ${value(points[i].value)}, ${titleCase(points[i].session.planName)}',
                                      excludeSemantics: true,
                                      child: InkWell(
                                        key: ValueKey('strength-point-$i'),
                                        borderRadius: AppRadius.control,
                                        onTap:
                                            () => setState(
                                              () =>
                                                  _sessionId =
                                                      points[i].session.id,
                                            ),
                                        child: const SizedBox.expand(),
                                      ),
                                    ),
                                  ),
                                for (final (i, left, labelWidth) in _dateLabels(
                                  context,
                                  centers,
                                  width,
                                ))
                                  Positioned(
                                    left: left,
                                    width: labelWidth,
                                    bottom: AppSpacing.sm,
                                    child: IgnorePointer(
                                      child: Text(
                                        formatDayMonth(points[i].session.date),
                                        key: ValueKey('strength-date-$i'),
                                        maxLines: 1,
                                        softWrap: false,
                                        textAlign: TextAlign.center,
                                        style: _dateStyle(context),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      top: height + 2,
                      right: 0,
                      child: IgnorePointer(
                        child: Text(
                          value(minimum),
                          key: const ValueKey('strength-axis-baseline'),
                          style: axisStyle,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
        const SizedBox(height: AppSpacing.lg),
        // Lands at once for a new dataset, like the readout; the unkeyed
        // wrapper keeps the key out of this column's own children.
        KeyedSubtree(
          child: StatisticsFigures(
            key: ValueKey(('figures', dataset)),
            values: [
              (
                'Change',
                change == null
                    ? 'Need 2 workouts'
                    // Read as an amount, no change in assistance would say
                    // Bodyweight.
                    : widget.progress.lowerIsBetter && change == 0
                    ? 'Same'
                    : formatSignedChange(change, value),
              ),
              // Less assistance is the better workout.
              (
                'Best in period',
                value(
                  widget.progress.lowerIsBetter ? raw.reduce(math.min) : high,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          '${points.length} ${points.length == 1 ? 'workout' : 'workouts'} in this period. Tap a point to inspect it.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  TextStyle _dateStyle(BuildContext context) => AppTypography.figures(
    fontSize: AppFontSize.labelSmall,
    color: textSecondaryColor(context),
  );

  /// The date labels to draw under the plot, as (point, left, width), newest
  /// first. A day with several workouts is named once, under its first; a
  /// label that would run into the one after it is left out instead, so the
  /// newest end, where the timeline opens, is always named.
  List<(int, double, double)> _dateLabels(
    BuildContext context,
    List<double> centers,
    double width,
  ) {
    final points = widget.progress.points;
    final labels = <(int, double, double)>[];
    var limit = width;
    for (var i = points.length - 1; i >= 0; i--) {
      final date = points[i].session.date;
      if (i > 0 && DateUtils.isSameDay(points[i - 1].session.date, date)) {
        continue;
      }
      final painter = TextPainter(
        text: TextSpan(text: formatDayMonth(date), style: _dateStyle(context)),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final labelWidth = painter.width.ceilToDouble() + 2;
      painter.dispose();
      final left =
          (centers[i] - labelWidth / 2)
              .clamp(0.0, math.max(0.0, width - labelWidth))
              .toDouble();
      if (left + labelWidth > limit) continue;
      labels.add((i, left, labelWidth));
      limit = left - AppSpacing.xs;
    }
    return labels;
  }
}
