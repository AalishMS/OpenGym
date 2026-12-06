import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../providers/settings_provider.dart';
import '../../theme/app_theme.dart';
import '../../theme/spacing.dart';
import '../../utils/statistics_format.dart';
import '../../utils/weight_units.dart';
import '../statistics/training_overview.dart';
import '../statistics/trend_line.dart';

/// One exercise's heaviest weight per workout, drawn in Strength's line
/// ([TrendLinePainter]: three guides, the line over a fading wash, a dot per
/// workout and the latest one marked), with its lowest, best and change
/// below as Stats sets its figures.
///
/// No axes: the numbers that matter are spelled out underneath.
class ProgressionSparkline extends StatelessWidget {
  final String exercise;

  /// Heaviest weight per workout in kilograms, oldest → newest.
  final List<double> values;

  const ProgressionSparkline({
    required this.exercise,
    required this.values,
    super.key,
  });

  static const double _height = 96;

  /// Room round the plot for the selection marker, so it is never clipped.
  static const double _inset = 8;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final weightUnit = SettingsProvider.unitOf(context);
    String weight(double kilograms) =>
        formatAnalyticsWeight(kilograms, weightUnit);

    final title = Text(
      exercise,
      style: textTheme.titleSmall?.copyWith(color: textPrimaryColor(context)),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );

    if (values.length < 2) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          title,
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Log it in two workouts to see a trend',
            style: textTheme.bodyMedium?.copyWith(
              color: textSecondaryColor(context),
            ),
          ),
        ],
      );
    }

    final low = values.reduce(math.min);
    final high = values.reduce(math.max);
    // Pad the band so a flat line doesn't collapse onto the frame edge.
    final pad = high == low ? 5.0 : (high - low) * 0.15;
    final minY = low - pad;
    final maxY = high + pad;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        title,
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          height: _height,
          child: Semantics(
            image: true,
            label: '$exercise heaviest weight by workout',
            value:
                'Oldest to newest. ${values.indexed.map((entry) => 'Workout ${entry.$1 + 1}: ${formatShownWeight(kilogramsToUnit(entry.$2, weightUnit), weightUnit)} ${weightUnitSpoken(weightUnit)}').join('; ')}',
            child: ExcludeSemantics(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth - _inset * 2;
                  const height = _height - _inset * 2;
                  final points = [
                    for (var i = 0; i < values.length; i++)
                      Offset(
                        _inset + width * i / (values.length - 1),
                        _inset +
                            height * (1 - (values[i] - minY) / (maxY - minY)),
                      ),
                  ];
                  return CustomPaint(
                    size: Size(constraints.maxWidth, _height),
                    painter: TrendLinePainter(
                      points: points,
                      selected: points.length - 1,
                      ink: accentColor(context),
                      wash: accentMutedColor(context),
                      ground: surfaceColor(context),
                      guide: hairlineColor(context),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        StatisticsFigures(
          values: [
            ('Lowest', weight(low)),
            ('Best', weight(high)),
            ('Change', formatSignedChange(values.last - values.first, weight)),
          ],
        ),
      ],
    );
  }
}
