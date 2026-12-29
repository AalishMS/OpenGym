import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/statistics.dart';
import '../../providers/settings_provider.dart';
import '../../services/coach/coach_entry.dart';
import '../../services/coach/coach_training_log.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/spacing.dart';
import '../../utils/statistics_format.dart';
import '../raised_card.dart';
import '../statistics/trend_line.dart';

/// A lift's line under an answer that talks about it: its latest value, how
/// far it has come, and the workouts between. Drawn from the training log, so
/// the figures are the ones Stats shows.
class CoachChartView extends StatelessWidget {
  /// The latest workouts drawn. More than this blurs into a scribble at the
  /// height a chat gives it.
  static const int maxPoints = 24;
  static const double _height = 88;

  final CoachChart chart;

  const CoachChartView(this.chart, {super.key});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final secondary = textSecondaryColor(context);
    final unit = SettingsProvider.unitOf(context);
    final metric = CoachTrainingLog.metricOf(chart.ref.metric);
    final progress = chart.progress;
    final all = progress.points;
    final points =
        all.length > maxPoints ? all.sublist(all.length - maxPoints) : all;
    String value(double number) =>
        formatProgressValue(number, metric, progress.fallback, unit);
    final change = points.last.value - points.first.value;
    final name = chart.ref.exercise;
    final measure = switch (progress.fallback) {
      ProgressFallback.none => metric.label,
      ProgressFallback.bestReps => 'Best reps',
      ProgressFallback.bestTime => 'Longest hold',
      ProgressFallback.assistance => 'Least assistance',
    };
    final from = formatStatisticsDate(points.first.session.date);
    final to = formatStatisticsDate(points.last.session.date);
    final changed =
        change == 0
            ? 'No change since $from'
            : '${formatSignedChange(change, value)} since $from';

    return Semantics(
      container: true,
      label:
          '$name, $measure. ${value(points.last.value)} on $to. $changed, '
          'over ${points.length} workouts.',
      child: ExcludeSemantics(
        child: Container(
          decoration: raisedDecoration(context),
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                name,
                style: textTheme.titleMedium?.copyWith(
                  color: textPrimaryColor(context),
                ),
              ),
              Text(
                measure,
                style: textTheme.bodySmall?.copyWith(color: secondary),
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  Text(
                    value(points.last.value),
                    style: AppTypography.headlineFigures(
                      fontSize: AppFontSize.displaySmall,
                      fontWeight: FontWeight.w600,
                      color: textPrimaryColor(context),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                    child: Text(
                      changed,
                      style: textTheme.bodySmall?.copyWith(color: secondary),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              SizedBox(
                height: _height,
                child: LayoutBuilder(
                  builder:
                      (context, constraints) => CustomPaint(
                        size: Size(constraints.maxWidth, _height),
                        painter: TrendLinePainter(
                          points: _offsets(points, constraints.maxWidth),
                          selected: points.length - 1,
                          ink: accentColor(context),
                          wash: accentMutedColor(context),
                          ground: surfaceColor(context),
                          guide: hairlineColor(context),
                        ),
                      ),
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (final point in [points.first, points.last])
                    Text(
                      formatDayMonth(point.session.date),
                      style: AppTypography.figures(
                        fontSize: AppFontSize.labelSmall,
                        color: secondary,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Each workout by its date and value, inset so the end markers aren't cut.
  static List<Offset> _offsets(
    List<ExerciseProgressPoint> points,
    double width,
  ) {
    const inset = 6.0;
    final values = [for (final point in points) point.value];
    final low = values.reduce(math.min);
    final high = values.reduce(math.max);
    final spread = math.max(high - low, math.max(high.abs() * 0.05, 1));
    final floor = low - spread * 0.15;
    final range = spread * 1.3;
    final first = points.first.session.date;
    final span = points.last.session.date.difference(first).inMinutes;
    return [
      for (final (index, point) in points.indexed)
        Offset(
          inset +
              (width - inset * 2) *
                  (span <= 0
                      ? index / (points.length - 1)
                      : point.session.date.difference(first).inMinutes / span),
          _height * (1 - (point.value - floor) / range),
        ),
    ];
  }
}
