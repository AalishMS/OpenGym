import 'package:flutter/material.dart';

import '../../providers/settings_provider.dart';
import '../../theme/app_theme.dart';
import '../../theme/spacing.dart';
import '../../utils/format.dart';
import '../../utils/plan_stats.dart';
import '../../utils/statistics_format.dart';
import '../home/plan_marker.dart';
import '../phrase_line.dart';
import 'dashboard_panel.dart';

/// Each plan's standing: its marker and name, how many workouts it has
/// logged and their volume, and when it was last trained. A row opens the
/// plan's workout, as a row on Home does.
class PlanStatusTile extends StatelessWidget {
  final List<PlanStat> stats;
  final void Function(PlanStat) onOpen;

  /// How many plans the rotation holds, for the markers' spoken `of N`.
  /// Defaults to the number of [stats].
  final int? planCount;

  const PlanStatusTile({
    required this.stats,
    required this.onOpen,
    this.planCount,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final weightUnit = SettingsProvider.unitOf(context);
    final count = planCount ?? stats.length;

    return DashboardRows(
      children: [
        for (final stat in stats)
          _PlanRow(
            stat: stat,
            count: count,
            weightUnit: weightUnit,
            onTap: () => onOpen(stat),
          ),
      ],
    );
  }
}

class _PlanRow extends StatelessWidget {
  final PlanStat stat;
  final int count;
  final String weightUnit;
  final VoidCallback onTap;

  const _PlanRow({
    required this.stat,
    required this.count,
    required this.weightUnit,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final secondary = textTheme.bodySmall?.copyWith(
      color: textSecondaryColor(context),
    );
    final name = titleCase(stat.plan.name);
    final number = stat.planIndex + 1;
    final details = [
      countOf(stat.plan.exercises.length, 'exercise'),
      if (stat.sessionCount > 0) ...[
        countOf(stat.sessionCount, 'workout'),
        '${formatExactVolume(stat.volumeKg.toDouble(), weightUnit)} volume',
      ],
    ];
    final last =
        stat.lastTrained == null
            ? 'Not trained yet'
            : formatDaysAgo(stat.lastTrained!);
    // Past 150% text the recency joins the details line instead of holding
    // a column of its own beside the name.
    final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.5;

    return Semantics(
      button: true,
      label: spokenPhrases([
        'Workout $number of $count',
        name,
        ...details,
        stat.lastTrained == null ? last : 'Last trained ${last.toLowerCase()}',
      ]),
      // Excluding the InkWell's own node drops its tap action too, so the
      // row offers it here.
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Row(
              children: [
                PlanMarker(plan: stat.plan, number: number, count: count),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: textTheme.titleMedium?.copyWith(
                          color: textPrimaryColor(context),
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: AppSpacing.xxs),
                      PhraseLine.text([
                        ...details,
                        if (largeText) last,
                      ], style: secondary),
                    ],
                  ),
                ),
                if (!largeText) ...[
                  const SizedBox(width: AppSpacing.md),
                  Text(last, style: secondary, textAlign: TextAlign.end),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
