import 'package:flutter/material.dart';

import '../../models/workout_session.dart';
import '../../providers/settings_provider.dart';
import '../../services/statistics_analytics_service.dart';
import '../../theme/app_theme.dart';
import '../../theme/spacing.dart';
import '../../utils/format.dart';
import '../../utils/statistics_format.dart';
import '../../utils/workout_context.dart';
import '../phrase_line.dart';
import 'dashboard_panel.dart';

/// Summary of the most recent workout, paired with the enclosing panel's
/// *View workout* (or *Resume*) action.
class LastSessionTile extends StatelessWidget {
  final WorkoutSession session;

  const LastSessionTile({required this.session, super.key});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final secondary = textTheme.bodySmall?.copyWith(
      color: textSecondaryColor(context),
    );
    final weightUnit = SettingsProvider.unitOf(context);

    var sets = 0;
    var volume = 0.0;
    var topWeight = 0.0;
    for (final exercise in session.exercises) {
      sets += exercise.sets.length;
      for (final set in exercise.sets) {
        // Assistance adds no load, as in Stats.
        volume += StatisticsAnalyticsService.loadOf(set) * set.reps;
        if (set.weight > topWeight) topWeight = set.weight;
      }
    }

    final name = titleCase(session.planName);
    final details = [
      workoutContext(session),
      countOf(session.exercises.length, 'exercise'),
      countOf(sets, 'set'),
      if (volume > 0) '${formatVolumeLoad(volume, weightUnit)} volume',
      if (topWeight > 0) 'Top ${formatAnalyticsWeight(topWeight, weightUnit)}',
    ];
    final when = [
      formatStatisticsDate(session.date),
      formatDaysAgo(session.date),
    ];

    return Semantics(
      container: true,
      label: spokenPhrases([name, ...details, ...when]),
      excludeSemantics: true,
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
          const SizedBox(height: AppSpacing.xs),
          PhraseLine.text(details, style: secondary),
          const SizedBox(height: AppSpacing.xxs),
          PhraseLine.text(when, style: secondary),
        ],
      ),
    );
  }
}
