import 'package:flutter/material.dart';

import '../../models/statistics.dart';
import '../../providers/settings_provider.dart';
import '../../services/exercise_catalog.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/spacing.dart';
import '../../utils/format.dart';
import '../../utils/statistics_format.dart';
import 'dashboard_panel.dart';

/// The newest of [records], as Stats lists them: the lift, the set that beat
/// its earlier best and how long ago that was, in rows ruled by hairlines.
class RecentRecordsTile extends StatelessWidget {
  final List<RecordEvent> records;
  final int limit;

  const RecentRecordsTile({required this.records, this.limit = 8, super.key});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final primary = textPrimaryColor(context);
    final secondary = textTheme.bodySmall?.copyWith(
      color: textSecondaryColor(context),
    );
    final weightUnit = SettingsProvider.unitOf(context);

    return DashboardRows(
      children: [
        for (final record in records.take(limit))
          Builder(
            builder: (context) {
              final set = formatSetSummary(
                record.leading.setWeight,
                record.leading.setReps,
                weightUnit,
                timed: ExerciseCatalog.isTimed(
                  record.exerciseName,
                  record.exerciseId,
                ),
              );
              final when = formatDaysAgo(record.session.date);
              return Semantics(
                container: true,
                label: spokenPhrases([record.exerciseName, set, when]),
                excludeSemantics: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          record.exerciseName,
                          style: textTheme.bodyMedium?.copyWith(color: primary),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            set,
                            style: AppTypography.figures(
                              fontSize: AppFontSize.labelLarge,
                              fontWeight: FontWeight.w600,
                              color: primary,
                            ),
                          ),
                          Text(when, style: secondary),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}
